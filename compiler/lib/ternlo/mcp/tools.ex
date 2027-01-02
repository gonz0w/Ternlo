defmodule Ternlo.MCP.Tools do
  @moduledoc false
  alias Ternlo.{Analysis, CheckReport, Preview}

  def list do
    point =
      object(
        %{line: %{type: "integer", minimum: 0}, character: %{type: "integer", minimum: 0}},
        ~w(line character)
      )

    edit =
      object(
        %{
          path: %{type: "string"},
          text: %{type: "string"},
          range: object(%{start: point, end: point}, ~w(start end))
        },
        ~w(path range text)
      )

    [
      tool(
        "ternlo_check",
        "Check saved sources offline. Return v1 diagnostics.",
        object(%{}, [])
      ),
      tool(
        "ternlo_query",
        "Inspect a qualified declaration and direct callers. Bind later pages to snapshot.",
        object(
          %{
            symbol: %{type: "string", minLength: 1},
            snapshot: %{type: "string"},
            limit: %{type: "integer", minimum: 1, maximum: 100},
            offset: %{type: "integer", minimum: 0}
          },
          ["symbol"]
        )
      ),
      tool(
        "ternlo_context",
        "Rank checked neighbors or compiler navigation hints within a UTF-8 byte budget.",
        object(
          %{
            subject: %{type: "string", minLength: 1, maxLength: 256},
            task: %{type: "string", enum: ~w(inspect change test diagnose)},
            budget: %{type: "integer", minimum: 256, maximum: 65536},
            cursor: %{type: "string"}
          },
          ["subject"]
        )
      ),
      tool(
        "ternlo_preview",
        "Check snapshot edits in memory and suggest affected tests. UTF-16 positions, zero based.",
        object(
          %{
            schema: %{type: "integer", const: 1},
            snapshot: %{type: "string"},
            edits: %{type: "array", items: edit, minItems: 1, maxItems: 100}
          },
          ~w(schema snapshot edits)
        )
      )
    ]
  end

  defp object(properties, required),
    do: %{type: "object", properties: properties, required: required, additionalProperties: false}

  defp tool(name, description, input),
    do: %{
      name: name,
      description: description,
      inputSchema: input,
      annotations: %{readOnlyHint: true, openWorldHint: false}
    }

  def run(root, "ternlo_check", args) when args == %{}, do: CheckReport.check(root)

  def run(root, "ternlo_query", %{"symbol" => key} = args) when is_binary(key) and key != "" do
    if Map.keys(args) -- ~w(symbol snapshot limit offset) == [] and
         is_binary(Map.get(args, "snapshot", "")) do
      opts =
        for k <- [:snapshot, :limit, :offset],
            name = Atom.to_string(k),
            Map.has_key?(args, name),
            do: {k, args[name]}

      Analysis.query(root, key, opts)
    else
      :invalid
    end
  end

  def run(root, "ternlo_context", %{"subject" => subject} = args) do
    if Map.keys(args) -- ~w(subject task budget cursor) == [] do
      options =
        for k <- [:task, :budget, :cursor],
            name = Atom.to_string(k),
            Map.has_key?(args, name),
            do: {k, args[name]}

      Ternlo.Context.fetch(root, subject, options)
    else
      :invalid
    end
  end

  def run(root, "ternlo_preview", args) when is_map(args), do: Preview.check(root, args)
  def run(_, _, _), do: :invalid
end
