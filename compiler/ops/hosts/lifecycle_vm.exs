Application.load(:ternlo)
Code.require_file("provider_check.exs", __DIR__)
Code.require_file("provider_loader.exs", __DIR__)
[root, json, mode] = System.argv()

store =
  case mode do
    "immutable" -> :immutable
    "process" -> :process
  end

case Ternlo.ProviderCheck.load_lifecycle(root, JSON.decode!(json), store) do
  :loaded ->
    Code.require_file("checked_lifecycle.exs", __DIR__)
    IO.puts(Atom.to_string(apply(Ternlo.CheckedLifecycle, :run, [store])))

  :rejected ->
    for m <- [
          :app,
          :member,
          :"std.provider",
          Ternlo.CheckedLifecycle,
          Ternlo.Lifecycle,
          Ternlo.ProcessStore,
          Ternlo.ValueStore
        ] do
      false = :code.is_loaded(m)
    end

    IO.puts("not_started")
end
