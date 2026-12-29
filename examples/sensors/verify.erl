%% Trusted M3 acceptance harness. The decoder itself comes from wire.ternlo.
non_existing = code:which(elixir),
non_existing = code:which('Elixir.Ternlo'),
{module, 'sensors.wire'} = code:load_file('sensors.wire'),
Vectors = [
    {<<"010000002A00D7">>, {ok, {'Reading',42,215}}},
    {<<"010000002AFFF6">>, {ok, {'Reading',42,-10}}},
    {<<"010000002A00">>, {error,'Malformed'}},
    {<<"010000002A00D700">>, {error,'Malformed'}},
    {<<"02">>, {error,'UnsupportedVersion'}}
],
lists:foreach(fun({Hex, Expected}) ->
    Actual = 'sensors.wire':decode(binary:decode_hex(Hex)),
    io:format("~s -> ~p~n", [Hex, Actual]),
    Expected = Actual
end, Vectors),
io:format("M3: 5/5 passed on OTP ~s~n", [erlang:system_info(otp_release)]),
halt(0).
