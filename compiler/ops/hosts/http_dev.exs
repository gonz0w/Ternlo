Code.require_file("loopback.exs", __DIR__)

defmodule Ternlo.HTTPDev do
  @moduledoc false
  alias Ternlo.{Ecosystem, Loopback, Project}

  def run(root, port) do
    Mix.start()
    :ok = Application.load(:ternlo)

    port =
      case Integer.parse(port) do
        {n, ""} when n == 0 or n in 1024..65535 -> n
        _ -> Mix.raise("expected port 0 or 1024..65535")
      end

    # Compile the verified snapshot. Never reopen source files after approval.
    plan = Ecosystem.verify(root)

    unless match?(
             [%{origin: "root", modules: ["web.app"], m: %{"capabilities" => []}}],
             Map.values(plan.all)
           ) and
             plan.data["web_inputs"] == %{} do
      Mix.raise(
        "expected one web.app source module, zero capabilities and no dependencies or web.json"
      )
    end

    with {:ok, [artifact]} <- Project.compile(plan.entries, :build),
         :ok <- Loopback.load_handler(artifact, :"web.app") do
      serve(port)
    else
      _ -> Mix.raise("incompatible HTTP handler contract")
    end
  end

  defp serve(port) do
    ref = make_ref()

    case Loopback.start(ref, {127, 0, 0, 1}, port, nil, :development) do
      {:ok, _} ->
        try do
          IO.puts("http://127.0.0.1:#{:ranch.get_port(ref)}")
          wait()
        after
          :ok = Loopback.stop(ref)
        end

      {:error, reason} ->
        Mix.raise("loopback startup failed: #{inspect(reason)}")
    end
  end

  defp wait do
    case IO.read(:stdio, :line) do
      :eof -> :ok
      {:error, _} -> :ok
      line -> if String.trim(line) != "stop", do: wait()
    end
  end
end

try do
  [root, port] = System.argv()
  Ternlo.HTTPDev.run(root, port)
rescue
  error in [Mix.Error, File.Error] ->
    IO.puts(:stderr, Exception.message(error))
    System.halt(1)
end
