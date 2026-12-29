%% Evaluate the public Ternlo API from a clean Erlang VM.
non_existing = code:which(elixir),
non_existing = code:which('Elixir.Ternlo'),
Rows = [{<<"east">>, 9, 340}, {<<"west">>, 8, 300}, {<<"east">>, 5, 210},
        {<<"west">>, 8, 300}, {<<"north">>, 1, -10}],
{3, [{<<"west">>, 8, 300}, {<<"east">>, 9, 340}]} = Report = 'core.dashboard':report(Rows),
{0, []} = 'core.dashboard':report([]),
{1, []} = 'core.dashboard':report([{<<"west">>, 1, 299}]),
{'$decimal',3000,3} = 'core.numbers':cost({'$decimal',20,1},{'$decimal',150,2}),
5000050000 = 'core.collections':total(lists:seq(1, 100000), 0),
io:format("M8 on OTP ~s, report ~p, 100000-element sum passed~n",
          [erlang:system_info(otp_release), Report]),
halt(0).
