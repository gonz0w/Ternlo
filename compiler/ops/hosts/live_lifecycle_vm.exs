Application.load(:ternlo)
Code.require_file("provider_check.exs", __DIR__)
Code.require_file("provider_loader.exs", __DIR__)
[root, json, mode] = System.argv()

{store, scenario} =
  case mode do
    "immutable" -> {:immutable, :trace}
    "process" -> {:process, :trace}
    "immutable-provider_loss" -> {:immutable, :provider_loss}
    "process-provider_loss" -> {:process, :provider_loss}
    "process-store_loss" -> {:process, :store_loss}
  end

case Ternlo.ProviderCheck.load_live_lifecycle(root, JSON.decode!(json), store) do
  :loaded ->
    Code.require_file("live_lifecycle.exs", __DIR__)
    IO.puts(Atom.to_string(apply(Ternlo.LiveLifecycle, :run, [store, scenario])))

  :rejected ->
    for m <- [
          :app,
          :member,
          :"std.provider",
          Ternlo.LiveLifecycle,
          Ternlo.Lifecycle,
          Ternlo.OTPProvider,
          Ternlo.ProcessStore,
          Ternlo.ValueStore
        ] do
      false = :code.is_loaded(m)
    end

    IO.puts("not_started")
end
