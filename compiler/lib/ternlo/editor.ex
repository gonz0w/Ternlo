defmodule Ternlo.Editor do
  @moduledoc "LSP features over a compiler snapshot. LSP uses UTF-16 offsets."
  alias Ternlo.Workspace, as: W

  @legend ~w(namespace type function parameter variable property keyword string number comment operator)
  def legend, do: @legend
  def uri(path), do: "file://" <> URI.encode(path, fn c -> URI.char_unreserved?(c) or c == ?/ end)

  def source_uri(root, path) do
    if W.registry?(root, path),
      do: String.replace_prefix(uri(path), "file:", "ternlo-pkg:"),
      else: uri(path)
  end

  def path("ternlo-pkg:" <> tail), do: path("file:" <> tail)

  def path(uri) do
    %URI{scheme: "file", path: p, host: host} = URI.parse(uri)
    true = host in ["", nil, "localhost"]
    Path.expand(URI.decode(p))
  end

  defp units(s), do: div(byte_size(:unicode.characters_to_binary(s, :utf8, {:utf16, :little})), 2)

  def pos(s, n) do
    parts = binary_part(s, 0, min(byte_size(s), n)) |> :binary.split("\n", [:global])
    %{line: length(parts) - 1, character: units(List.last(parts))}
  end

  def offset(s, %{"line" => line, "character" => char}) do
    lines = :binary.split(s, "\n", [:global])
    prefix = lines |> Enum.take(line) |> Enum.map(&[&1, "\n"]) |> IO.iodata_length()
    min(byte_size(s), prefix + skip(Enum.at(lines, line, ""), char, 0))
  end

  defp skip(<<c::utf8, rest::binary>>, n, i) when n > 0 do
    skip(rest, n - if(c > 65535, do: 2, else: 1), i + byte_size(<<c::utf8>>))
  end

  defp skip(_, _, i), do: i
  def range(s, a, b), do: %{start: pos(s, a), end: pos(s, b)}

  def diagnostic(s, d) do
    %{
      source: "ternlo",
      severity: 1,
      code: d.code,
      range: range(s, d.start, d.stop),
      message: d.message <> "\n" <> Ternlo.Help.explain(d.code)
    }
  end

  def feature(method, p, s) do
    path = path(p["textDocument"]["uri"])
    text = Map.fetch!(s.buffers, path)
    root = W.root(path, s.root || Path.dirname(path))
    i = s.indexes[root]
    n = if p["position"], do: offset(text, p["position"]), else: 0
    # Direct callers supply a checked index. LSP also tracks invalid overlays.
    current =
      case s do
        %{valid: valid} -> Map.get(valid, root, false)
        _ -> true
      end

    hit = if i && current && i.sources[path] == text, do: W.at(i, path, n)

    case method do
      "textDocument/formatting" ->
        case !W.registry?(root, path) && Ternlo.Formatter.format(text) do
          {:ok, new} when new != text -> [%{range: range(text, 0, byte_size(text)), newText: new}]
          _ -> []
        end

      "textDocument/semanticTokens/full" ->
        %{data: semantic(i, path, text)}

      "textDocument/completion" ->
        complete(i, path, text, n)

      "textDocument/codeAction" ->
        fixes(i, path, text, p, s)

      "textDocument/hover" ->
        if hit do
          {key, d, a, b} = hit
          identity = if is_binary(key), do: key <> "\n", else: ""

          %{
            contents: %{kind: "plaintext", value: String.trim(identity <> d.sig <> "\n" <> d.doc)},
            range: range(text, a, b)
          }
        end

      "textDocument/definition" ->
        if hit do
          {_, d, _, _} = hit
          if d.path, do: location(i, d.path, d.start, d.stop)
        end

      "textDocument/references" ->
        if hit do
          {key, d, _, _} = hit

          for {file, a, b} <- references(i, key),
              p["context"]["includeDeclaration"] || file != d.path || a != d.start,
              do: location(i, file, a, b)
        else
          []
        end

      "textDocument/prepareRename" ->
        if renameable?(i, hit, s) do
          {_, d, a, b} = hit
          %{range: range(text, a, b), placeholder: d.name}
        end

      "textDocument/rename" ->
        rename(i, hit, p["newName"], s)

      "textDocument/documentSymbol" ->
        if i && i.sources[path] == text do
          for {key, d} <- i.defs,
              d.path == path,
              is_binary(key),
              d.stop <= byte_size(text),
              d.kind != :property,
              r = range(text, d.start, d.stop),
              do: %{
                name: d.name,
                kind: if(d.kind == :function, do: 12, else: 5),
                range: r,
                selectionRange: r
              }
        else
          []
        end

      _ ->
        throw({:rpc, -32601, "Unsupported method"})
    end
  end

  defp location(i, path, a, b),
    do: %{uri: source_uri(i.root, path), range: range(Map.get(i.sources, path, ""), a, b)}

  defp references(i, key) do
    for {{file, start}, {^key, stop}} <- i.uses, do: {file, start, stop}
  end

  defp renameable?(i, {key, d, _, _}, s),
    do:
      d.kind in [:function, :variable, :parameter] and d.path != nil and
        not String.starts_with?(d.mod, "std.") and
        Enum.all?(references(i, key), fn {path, _, _} -> editable?(i, path, s) end)

  defp renameable?(_, _, _), do: false

  defp editable?(i, path, s),
    do:
      Map.has_key?(i.sources, path) and W.inside?(path, s.root || i.root) and
        not W.registry?(i.root, path)

  defp rename(i, hit, new, s) do
    unless renameable?(i, hit, s) and W.valid_name?(new) and Map.get(s.valid, i.root, false),
      do: throw({:rpc, -32602, "Choose a valid local or function name in a checked project"})

    {key, d, _, _} = hit
    edits = Enum.group_by(references(i, key), &elem(&1, 0))

    if Enum.any?(i.defs, fn {other, v} ->
         other != key and v.name == new and Map.has_key?(edits, v.path)
       end),
       do: throw({:rpc, -32602, "That name is already bound in an affected file"})

    {sources, changes} =
      Enum.reduce(edits, {i.sources, %{}}, fn {file, xs}, {src, changes} ->
        source = src[file]

        {modified, changeset} =
          Enum.sort(xs, :desc)
          |> Enum.reduce({source, []}, fn {_, a, b}, {text, acc} ->
            unless binary_part(text, a, b - a) == d.name,
              do: throw({:rpc, -32602, "Cannot safely rename an indirect reference"})

            {replace(text, a, b, new), [%{range: range(source, a, b), newText: new} | acc]}
          end)

        {Map.put(src, file, modified), Map.put(changes, uri(file), changeset)}
      end)

    case Ternlo.Project.check(sources, i.queries) do
      {:ok, _} -> %{changes: changes}
      _ -> throw({:rpc, -32602, "Rename would make the project invalid"})
    end
  end

  defp replace(text, a, b, value),
    do: binary_part(text, 0, a) <> value <> binary_part(text, b, byte_size(text) - b)

  defp complete(nil, _, _, _), do: []

  defp complete(i, path, text, n) do
    {receiver, prefix} = prefix(text, n)
    imports = Map.get(i.imports, path, %{})
    mod = i.modules[path]
    target = imports[receiver]

    locals =
      for {k, d} <- i.defs, is_tuple(k), d.path == path, d.start < n and n <= d.limit, do: d

    owner =
      Enum.find_value(locals, fn d ->
        if d.name == receiver do
          type = Ternlo.Checker.Types.base(d.type)

          if is_binary(type),
            do: if(String.contains?(type, "."), do: type, else: mod <> "." <> type)
        end
      end)

    items =
      for {key, d} <- i.defs,
          is_binary(key),
          String.starts_with?(d.name, prefix),
          d.mod == mod or d.public,
          (cond do
             receiver == nil -> d.kind != :property and (d.mod == mod or imports[d.name] == key)
             owner != nil -> Map.get(d, :owner) == owner
             true -> d.mod == target and d.kind != :property
           end),
          do: d

    extras =
      if receiver == nil do
        names =
          for {name, target} <- imports,
              not Map.has_key?(i.defs, target),
              do: %{name: name, kind: :module, sig: target, doc: ""}

        Enum.filter(locals ++ names, &String.starts_with?(&1.name, prefix))
      else
        []
      end

    for d <- Enum.sort_by(items ++ extras, & &1.name) do
      kind = Map.get(%{function: 3, variable: 6, parameter: 6, module: 9, property: 5}, d.kind, 7)
      %{label: d.name, kind: kind, detail: d.sig, documentation: d.doc}
    end
  end

  defp prefix(text, n) do
    case Regex.run(~r/(?:([A-Za-z_]\w*)\.)?([A-Za-z_0-9]*)\z/, binary_part(text, 0, n)) do
      [_, receiver, pre] -> {if(receiver != "", do: receiver), pre}
      _ -> {nil, ""}
    end
  end

  defp fixes(nil, _, _, _, _), do: []

  defp fixes(i, path, text, p, s) do
    for d <- p["context"]["diagnostics"] || [],
        editable?(i, path, s),
        d["code"] == "E1004",
        a = offset(text, d["range"]["start"]),
        b = offset(text, d["range"]["end"]),
        b > a,
        old = binary_part(text, a, b - a),
        c <- complete(i, path, text, a),
        c.label != old,
        String.jaro_distance(c.label, old) >= 0.82,
        updated = replace(text, a, b, c.label),
        match?(
          {:ok, _},
          Ternlo.Project.check(W.sources(i.root, Map.put(s.buffers, path, updated)), i.queries)
        ) do
      %{
        title: "Change to #{c.label}",
        kind: "quickfix",
        diagnostics: [d],
        edit: %{changes: %{uri(path) => [%{range: d["range"], newText: c.label}]}}
      }
    end
  end

  defp semantic(i, path, text) do
    case Ternlo.BootstrapLexer.scan(text) do
      {:ok, ts} ->
        {items, _} =
          Enum.map_reduce(ts, {0, 0, 0, 0}, fn t, {line, col, previous_x, offset} = acc ->
            kind = classify(t, i, path)

            if kind && not String.contains?(t.text, "\n") do
              y = t.line - 1
              gap = binary_part(text, offset, t.start - offset)

              x =
                if line == y,
                  do: col + units(gap),
                  else: units(List.last(:binary.split(gap, "\n", [:global])))

              size = units(t.text)

              {[
                 y - line,
                 if(y == line, do: x - previous_x, else: x),
                 size,
                 Enum.find_index(@legend, &(&1 == kind)),
                 0
               ], {y, x + size, x, t.stop}}
            else
              {[], acc}
            end
          end)

        List.flatten(items)

      _ ->
        []
    end
  end

  defp classify(t, i, path) do
    case t.kind do
      k when k in [:doc, :comment] ->
        "comment"

      k when k in [:string, :raw, :interpolated, :multi] ->
        "string"

      k when k in [:int, :duration, :float, :decimal] ->
        "number"

      :keyword ->
        "keyword"

      :type ->
        "type"

      :name ->
        with %{uses: uses, defs: defs} <- i,
             {key, _} <- uses[{path, t.start}],
             %{kind: k} when k in [:function, :parameter, :property] <- defs[key] do
          Atom.to_string(k)
        else
          _ -> if i && get_in(i, [:imports, path, t.text]), do: "namespace", else: "variable"
        end

      :symbol ->
        if t.text in ~w(+ - * / = == ! => -> |> <= >= != ?), do: "operator"

      _ ->
        nil
    end
  end
end
