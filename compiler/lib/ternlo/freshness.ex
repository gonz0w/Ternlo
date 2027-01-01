defmodule Ternlo.Freshness do
  @moduledoc false

  # Called only after fast.exs has checked the inventory against the
  # local receipt. Distribute adjacent files across a bounded set of tasks.
  @batches 8
  def verifier(inventory) do
    # Verify parents in traversal order before reading any file beneath them.
    {dirs, files} = Enum.split_with(inventory, fn {_, kind, _} -> kind == :directory end)

    batches =
      files
      |> Enum.with_index()
      |> Enum.group_by(fn {_, i} -> rem(i, @batches) end, &elem(&1, 0))
      |> Map.values()

    fn -> Enum.all?(dirs, &same?/1) and check_files(batches) end
  end

  defp check_files(batches) do
    tasks =
      Enum.map(batches, fn entries -> Task.async(fn -> Enum.all?(entries, &same?/1) end) end)

    tasks |> Task.await_many(:infinity) |> Enum.all?()
  end

  defp same?({path, kind, expected}) do
    case :file.read_link_info(path, [:raw, time: :posix]) do
      {:ok, info} when elem(info, 2) == kind -> matches?(kind, path, expected)
      _ -> false
    end
  end

  defp matches?(:regular, path, expected) do
    case :file.read_file(path, [:raw]) do
      {:ok, data} -> :crypto.hash(:sha256, data) == expected
      _ -> false
    end
  end

  defp matches?(:directory, path, expected) do
    case File.ls(path) do
      {:ok, names} -> Enum.sort(names) == expected
      _ -> false
    end
  end
end
