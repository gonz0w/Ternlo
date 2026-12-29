defmodule Ternlo.Compatibility do
  @moduledoc "Check the public API recorded in version 1 Ternlo build manifests."
  def check(old, new) do
    baseline = load(old)
    current = load(new)

    for {name, old} <- baseline do
      next = current[name] || Mix.raise("C1601 missing module #{name}")

      if old["otp"] != next["otp"], do: Mix.raise("C1701 OTP target changed for #{name}")

      for kind <- ["exports", "types"], item <- old[kind] do
        unless item in next[kind],
          do: Mix.raise("C1602 changed or removed #{name}.#{item["name"]}")
      end
    end

    map_size(baseline)
  end

  defp load(root) do
    files = Path.wildcard(Path.join(root, "*.ternlo.json"))
    if files == [], do: Mix.raise("C1603 no manifests in #{root}")

    Enum.reduce(files, %{}, fn file, acc ->
      with {:ok, %{"format" => 1, "module" => name, "exports" => xs, "types" => ts} = m} <-
             JSON.decode(File.read!(file)),
           true <- is_binary(name) and is_list(xs) and is_list(ts) and not Map.has_key?(acc, name),
           true <-
             Enum.all?([xs, ts], fn items ->
               Enum.all?(items, fn item -> is_map(item) and is_binary(item["name"]) end) and
                 Enum.uniq_by(items, & &1["name"]) == items
             end) do
        Map.put(acc, name, m)
      else
        _ -> Mix.raise("C1603 invalid or duplicate manifest #{file}")
      end
    end)
  end
end
