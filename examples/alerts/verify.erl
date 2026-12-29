%% Execute the two compiled modules on stock OTP.
non_existing = code:which(elixir),
non_existing = code:which('Elixir.Ternlo'),
Default = 'dashboard.main':main(),
Critical = 'dashboard.main':critical(),
io:format("Default (30 C) ~p~nLimit 34 C ~p~n", [Default, Critical]),
[<<"west: 30 C">>, <<"east: 34 C">>] = Default,
[<<"east: 34 C">>] = Critical,
[] = 'dashboard.alerts':alerts([], 30),
false = erlang:function_exported('dashboard.main', default_digest, 0),
io:format("M4 passed on OTP ~s~n", [erlang:system_info(otp_release)]),
halt(0).
