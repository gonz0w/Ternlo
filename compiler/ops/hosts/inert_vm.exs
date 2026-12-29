Application.load(:ternlo)
hosts = __DIR__
[root, json, mode] = System.argv()
Code.require_file("provider_check.exs", hosts)
Code.require_file("provider_loader.exs", hosts)

if mode == "collision" do
  defmodule :member do
  end
end

pins = JSON.decode!(json)

result =
  if mode == "check_only",
    do: Ternlo.ProviderCheck.verify(root),
    else: Ternlo.ProviderLoader.run_inert(root, Map.delete(pins, "operator"))

result =
  if mode == "reuse" and result == :inert_verified do
    g = make_ref()
    Process.put(:ternlo_inert_slot, {g, System.monotonic_time(:millisecond) + 2000})
    {:ok, :unit} = apply(:app, :run, [g])
    {:error, :Rejected} = apply(:app, :run, [g])
    %{calls: 2, receipt: :invalid} = Process.get(:ternlo_inert_receipt)
    :rejected = Ternlo.ProviderLoader.run_inert(root, pins)
    :single_use
  else
    result
  end

loaded = for m <- [:app, :member, :"std.provider"], :code.is_loaded(m) != false, do: m
IO.inspect({result, loaded}, limit: :infinity)
