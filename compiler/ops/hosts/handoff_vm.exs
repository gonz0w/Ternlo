Application.load(:ternlo)
Code.require_file("provider_check.exs", __DIR__)
Code.require_file("provider_loader.exs", __DIR__)
[root, json, mode] = System.argv()

case Ternlo.ProviderCheck.load_handoff(root, JSON.decode!(json)) do
  :loaded ->
    Code.require_file("checked_handoff.exs", __DIR__)
    IO.puts(Atom.to_string(apply(Ternlo.CheckedHandoff, :run, [mode])))

  :rejected ->
    for m <- [:app, :member, :"std.provider", Ternlo.CheckedHandoff, Ternlo.CrossRequest] do
      false = :code.is_loaded(m)
    end

    IO.puts("not_started")
end
