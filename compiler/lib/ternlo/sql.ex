defmodule Ternlo.SQL do
  @moduledoc "Offline PostgreSQL subset. Accept only simple scoped statements and typed placeholders."
  @id ~r/\A[a-z][a-z0-9_]{0,49}\z/
  @types %{
    "bigint" => "Int",
    "integer" => "Int",
    "smallint" => "Int",
    "text" => "String",
    "boolean" => "Bool"
  }

  def load(root) do
    schema = File.read!(Path.join(root, "sql/schema.json")) |> :json.decode()
    %{"scope" => scope, "tables" => tables} = schema

    require_sql(
      length(scope) == 2 and length(Enum.uniq(scope)) == 2,
      "two distinct scope columns required"
    )

    for {name, table} <- tables do
      identifier(name)

      for {column, type} <- table["columns"] do
        identifier(column)

        require_sql(
          is_binary(type) and
            (type in Map.keys(@types) or type in Enum.map(Map.keys(@types), &(&1 <> "?"))),
          "unknown column type"
        )
      end

      require_sql(
        Enum.take(table["key"], 2) == scope and
          Enum.all?(scope, &(table["columns"][&1] == "bigint")),
        "scope must prefix key"
      )

      for k <- table["key"],
          do: require_sql(table["columns"][k] in Map.keys(@types), "invalid key")
    end

    queries =
      for file <- Path.wildcard(Path.join(root, "sql/queries/*.sql")), into: %{} do
        {identifier(Path.basename(file, ".sql")), parse(File.read!(file), schema)}
      end

    require_sql(map_size(queries) > 0, "missing named queries")

    checks =
      for {name, table} <- Enum.sort(tables) do
        rel = "'public.#{name}'::regclass"

        tests =
          for {col, t} <- Enum.sort(table["columns"]) do
            base = String.trim_trailing(t, "?")

            "EXISTS(SELECT FROM pg_catalog.pg_attribute WHERE attrelid=#{rel} AND attname='#{col}' AND NOT attisdropped AND atttypid='#{base}'::regtype AND attnotnull=#{base == t})"
          end

        keys = Enum.map_join(table["key"], ",", &"'#{&1}'")

        primary =
          "EXISTS(SELECT FROM pg_catalog.pg_constraint c WHERE c.conrelid=#{rel} AND c.contype='p' AND ARRAY(SELECT a.attname::text FROM unnest(c.conkey) WITH ORDINALITY AS k(n,i) JOIN pg_catalog.pg_attribute a ON a.attrelid=c.conrelid AND a.attnum=k.n ORDER BY k.i)=ARRAY[#{keys}])"

        perms =
          for op <-
                Enum.uniq(
                  for {_, q} <- queries, String.contains?(q.sql, "public.#{name} "), do: q.op
                ) do
            priv = if op == "read", do: "select", else: op
            "has_table_privilege(#{rel},'#{priv}')"
          end

        Enum.join([primary | tests] ++ perms, " AND ")
      end

    check = "SELECT current_user='ternlo_app' AND " <> Enum.join(checks, " AND ")
    schema |> Map.put("queries", queries) |> Map.put("check", check)
  end

  def signature(queries, name, at) do
    q = queries[name] || Ternlo.Checker.Types.fail(at, "E9001", "unknown checked query #{name}")
    args = Enum.map(Enum.drop(q.params, 2), &type/1)
    result = Enum.map(q.results, &type/1)
    row = if length(result) == 1, do: hd(result), else: {"#tuple", result}
    {["Database" | args] ++ ["Deadline"], {"Result", [{"List", [row]}, "ServiceError"]}}
  end

  defp type(t) do
    name = Map.fetch!(@types, String.trim_trailing(t, "?"))
    if String.ends_with?(t, "?"), do: {"Option", [name]}, else: name
  end

  def select(
        schema,
        %{
          "from" => table,
          "select" => cols,
          "where" => filters,
          "descending" => order,
          "limit" => n
        } = plan
      )
      when map_size(plan) == 5 and is_list(cols) and is_list(filters) and is_integer(n) and
             n in 1..100 do
    for key <- [table, order] ++ cols ++ filters, do: identifier(key)

    predicates =
      (schema["scope"] ++ filters)
      |> Enum.with_index(1)
      |> Enum.map_join(" AND ", fn {key, i} -> "#{key} = $#{i}" end)

    parse(
      "SELECT #{Enum.join(cols, ", ")} FROM public.#{table} WHERE #{predicates} ORDER BY #{order} DESC LIMIT #{n}",
      schema
    )
  end

  def select(_, _), do: Mix.raise("S9001 invalid select plan")

  def parse("{" <> _ = json, schema), do: select(schema, :json.decode(json))

  def parse(text, %{"scope" => scope, "tables" => tables}) do
    require_sql(byte_size(text) <= 16384, "query too large")
    sql = text |> String.trim() |> String.replace(~r/\s+/, " ") |> String.downcase()

    {op, name, params, cols, order, key} =
      case Regex.run(
             ~r/^select ([a-z0-9_, ]+) from public\.([a-z0-9_]+) where ([a-z0-9_$= ]+?)(?: order by ([a-z0-9_]+) (asc|desc))? limit ([0-9]+)$/,
             sql
           ) do
        [_, cols, name, where, order, _, limit] ->
          require_sql(
            byte_size(limit) <= 3 and String.to_integer(limit) in 1..100,
            "limit outside 1..100"
          )

          {"read", name, filters(where), csv(cols), order, nil}

        _ ->
          write(sql)
      end

    table = tables[name] || Mix.raise("S9001 unknown table #{name}")
    require_sql(Enum.take(params, 2) == scope, "bind both scope columns first")

    require_sql(
      length(params) == length(Enum.uniq(params)) and length(params) <= 64,
      "duplicate or excessive parameters"
    )

    require_sql(length(cols) in 1..32, "invalid result width")
    if order != "", do: column(table, order)
    if key, do: require_sql(key == table["key"], "conflict key mismatch")

    if op == "insert" do
      required = for {k, t} <- table["columns"], not String.ends_with?(t, "?"), do: k
      require_sql(required -- params == [], "missing non-null insert columns")
    end

    %{
      sql: sql,
      op: op,
      params: Enum.map(params, &column(table, &1)),
      results: Enum.map(cols, &column(table, &1))
    }
  end

  defp write(sql) do
    insert =
      ~r/^insert into public\.([a-z0-9_]+) \(([a-z0-9_, ]+)\) values \(([$0-9, ]+)\) on conflict \(([a-z0-9_, ]+)\) do nothing returning ([a-z0-9_, ]+)$/

    update =
      ~r/^update public\.([a-z0-9_]+) set ([a-z0-9_$=, ]+) where ([a-z0-9_$= ]+) returning ([a-z0-9_, ]+)$/

    delete = ~r/^delete from public\.([a-z0-9_]+) where ([a-z0-9_$= ]+) returning ([a-z0-9_, ]+)$/

    cond do
      m = Regex.run(insert, sql) ->
        [_, name, fields, values, key, cols] = m
        params = csv(fields)
        require_sql(csv(values) == Enum.map(1..length(params), &"$#{&1}"), "wrong placeholders")
        {"insert", name, params, csv(cols), "", csv(key)}

      m = Regex.run(update, sql) ->
        [_, name, changes, where, cols] = m
        predicates = filters(where)
        require_sql(length(predicates) >= 2, "unscoped update")

        {"update", name, predicates ++ assignments(csv_raw(changes), length(predicates) + 1),
         csv(cols), "", nil}

      m = Regex.run(delete, sql) ->
        [_, name, where, cols] = m
        {"delete", name, filters(where), csv(cols), "", nil}

      true ->
        Mix.raise("S9001 unsupported statement")
    end
  end

  defp filters(where), do: assignments(String.split(where, " and "), 1)

  defp assignments(parts, start) do
    Enum.with_index(parts, start)
    |> Enum.map(fn {pair, i} ->
      case String.split(pair, "=") |> Enum.map(&String.trim/1) do
        [name, param] ->
          require_sql(param == "$#{i}", "expected $#{i}")
          identifier(name)

        _ ->
          Mix.raise("S9001 expected equality predicate")
      end
    end)
  end

  defp csv_raw(s), do: Enum.map(String.split(s, ","), &String.trim/1)
  defp csv(s), do: csv_raw(s)

  defp column(table, k),
    do: table["columns"][identifier(k)] || Mix.raise("S9001 unknown column #{k}")

  defp identifier(k) do
    require_sql(is_binary(k) and Regex.match?(@id, k), "invalid identifier")
    k
  end

  defp require_sql(false, msg), do: Mix.raise("S9001 " <> msg)
  defp require_sql(true, _), do: :ok
end
