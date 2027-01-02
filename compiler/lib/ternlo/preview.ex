defmodule Ternlo.Preview do
  @moduledoc "Bounded UTF-16 edits against an accepted snapshot. Never saves or executes edits."
  alias Ternlo.{Analysis, CheckReport, Ecosystem, Editor, Impact, Project}

  @max_bytes 1_048_576

  def read(path) do
    with data when is_binary(data) and byte_size(data) <= @max_bytes <-
           read_bytes(),
         {:ok, request} <- JSON.decode(data) do
      check(path, request)
    else
      _ -> Analysis.error("invalid_request")
    end
  end

  # Read raw UTF-8 bytes without the terminal transcoding them before JSON.decode.
  defp read_bytes do
    encoding = :io.getopts(:standard_io)[:encoding]
    :ok = :io.setopts(:standard_io, encoding: :latin1)

    try do
      IO.binread(:stdio, @max_bytes + 1)
    after
      :io.setopts(:standard_io, encoding: encoding)
    end
  end

  def check(path, %{"schema" => 1, "snapshot" => id, "edits" => edits} = request)
      when map_size(request) == 3 and is_binary(id) and is_list(edits) and length(edits) in 1..100 do
    root = Path.expand(path)

    if Ecosystem.active?(root) or File.exists?(Path.join(root, "project.toml")),
      do: reject("package_preview_unsupported")

    with {:ok, base} <- Analysis.open(root) do
      if id != base.snapshot, do: reject("stale")
      files = Map.new(base.sources, fn {file, _} -> {Path.relative_to(file, base.root), file} end)
      groups = edits |> Enum.map(&validate(&1, base, files)) |> Enum.group_by(&elem(&1, 0))

      total =
        for {_, changes} <- groups, {_, _, _, text} <- changes, reduce: 0 do
          sum -> sum + byte_size(text)
        end

      if total > @max_bytes, do: reject("invalid_request")

      sources =
        Enum.reduce(groups, base.sources, fn {file, changes}, acc ->
          Map.update!(acc, file, &replace(&1, Enum.sort(changes)))
        end)

      compare(base, groups, sources)
    end
  catch
    {:preview, "stale"} -> Analysis.error("stale", %{freshness: "stale"})
    {:preview, reason} -> Analysis.error(reason)
  end

  def check(_, %{"schema" => v}) when v != 1, do: Analysis.error("unsupported_schema")
  def check(_, _), do: Analysis.error("invalid_request")

  defp reject(reason), do: throw({:preview, reason})

  defp validate(
         %{"path" => path, "text" => text, "range" => %{"start" => first, "end" => last} = range} =
           edit,
         base,
         files
       )
       when map_size(edit) == 3 and map_size(range) == 2 and is_binary(path) and is_binary(text) do
    file = files[path] || reject("invalid_path")
    # Only exact indexed names qualify. Do not normalize an untrusted path into one.
    Enum.reduce(Path.split(path), base.root, fn part, parent ->
      current = Path.join(parent, part)
      expected = if current == file, do: :regular, else: :directory
      unless match?({:ok, %{type: ^expected}}, File.lstat(current)), do: reject("invalid_path")
      current
    end)

    if byte_size(text) > @max_bytes or not String.valid?(text), do: reject("invalid_edit")
    source = base.sources[file]
    start = offset(source, first)
    stop = offset(source, last)
    if stop < start, do: reject("invalid_range")
    {file, start, stop, text}
  end

  defp validate(_, _, _), do: reject("invalid_edit")

  defp offset(source, %{"line" => line, "character" => col} = point)
       when map_size(point) == 2 and is_integer(line) and line >= 0 and is_integer(col) and
              col >= 0 do
    n = Editor.offset(source, point)
    unless Editor.pos(source, n) == %{line: line, character: col}, do: reject("invalid_range")
    n
  end

  defp offset(_, _), do: reject("invalid_range")

  defp replace(source, edits) do
    {chunks, pos, _} =
      Enum.reduce(edits, {[], 0, nil}, fn {_, start, stop, text}, {acc, pos, previous} ->
        if start < pos or start == previous, do: reject("overlap")
        {[text, binary_part(source, pos, start - pos) | acc], stop, start}
      end)

    tail = binary_part(source, pos, byte_size(source) - pos)
    IO.iodata_to_binary(Enum.reverse([tail | chunks]))
  end

  defp compare(base, groups, sources) do
    {after_index, added} =
      case Project.check(sources, base.queries) do
        {:ok, entries} ->
          if Enum.any?(
               entries,
               &String.starts_with?(Ternlo.Checker.Imports.name(&1.checked.tree), "pkg.")
             ),
             do: reject("package_preview_unsupported")

          {Analysis.index(base.root, entries), []}

        {:error, file, ds} ->
          {nil, CheckReport.diagnostics(base.root, file, sources[file], ds)}
      end

    {impacted, tests} = Impact.report(base, after_index, groups)

    result = %{
      schema: 1,
      snapshot: base.snapshot,
      units: "utf-16",
      valid: added == [],
      added: added,
      removed: [],
      impacted: impacted,
      tests: tests,
      coverage: "partial",
      full_checks_required: true
    }

    {if(result.valid, do: 0, else: 1), result}
  end
end
