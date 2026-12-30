Application.load(:ternlo)
Code.require_file("provider_check.exs", __DIR__)
Code.require_file("provider_loader.exs", __DIR__)

[root, json, mode] = System.argv()

scenario =
  case mode do
    "renew" -> :renew
    "revoke" -> :revoke
  end

# The live broker scripts are absent until the approved batch is loaded.
case Ternlo.ProviderCheck.load_otp(root, JSON.decode!(json)) do
  :loaded ->
    Code.require_file("checked_otp.exs", __DIR__)
    result = apply(Ternlo.CheckedOTP, :run, [scenario])
    IO.puts(Atom.to_string(result))

  :rejected ->
    for m <- [:app, :member, :"std.provider", Ternlo.OTPBroker, Ternlo.OTPProvider] do
      false = :code.is_loaded(m)
    end

    IO.puts("not_started")
end
