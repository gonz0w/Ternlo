defmodule Ternlo.BuildCache do
  @moduledoc """
  Opt-in local codegen cache for trusted builds. The key is the exact OTP input,
  compiler worker and toolchain. Check and lower the whole graph on every build.
  """
  alias Ternlo.Registry

  def open(dir) do
    File.mkdir_p!(dir)
    Registry.directory(dir)
    worker = Application.app_dir(:ternlo, "priv/compile.escript")

    target =
      {System.otp_release(), :erlang.system_info(:version), :compile.module_info(:md5),
       :erlang.system_info(:system_architecture), File.read!(worker)}

    %{dir: dir, target: :erlang.term_to_binary(target), stats: :atomics.new(2, [])}
  end

  def stats(c), do: %{hits: :atomics.get(c.stats, 1), misses: :atomics.get(c.stats, 2)}

  def fetch(nil, _, compile), do: compile.()

  def fetch(c, forms, compile) do
    key = Registry.hash([c.target, forms])
    path = Path.join(c.dir, key <> ".cache")

    with {:ok, %{type: :regular, size: size}} when size <= 32_000_000 <- File.lstat(path),
         {:ok, <<digest::binary-size(64), beam::binary>>} <- File.read(path),
         true <- digest == Registry.hash([key, beam]) do
      :atomics.add(c.stats, 1, 1)
      {:ok, beam}
    else
      _ ->
        :atomics.add(c.stats, 2, 1)

        with {:ok, beam} <- compile.() do
          Registry.replace(path, [Registry.hash([key, beam]), beam])
          {:ok, beam}
        end
    end
  end
end
