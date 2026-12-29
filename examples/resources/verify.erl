%% Trusted test harness. The application cannot inspect or close a raw descriptor.
non_existing = code:which(elixir),
non_existing = code:which('Elixir.Ternlo'),
[Path] = init:get_plain_arguments(),
Host = ternlo_rt:open([supervisor,output,{input,Path}]),
{ok,{'Grants',_,_,Input,denied}} = ternlo_rt:grants(Host),
{ok,<<"OK\n">>} = 'demo.resources':load(Input,3),
{error,'Overloaded'} = 'demo.resources':load(Input,2),
{error,'Denied'} = 'demo.resources':load(denied,3),
fault = try 'demo.probe':fault(Input,0) catch error:badarith -> fault end,
#{active:=0,opened:=3,closed:=3} = ternlo_resource:stats(Input),
io:format("PASS normal return, read limit, denied grant and arithmetic fault~n"),
Parent = self(),
Wait = fun() -> Parent ! holding, receive finish -> unit end end,
{Borrower,Ref} = spawn_monitor(fun()-> 'demo.probe':hold(Input,Wait) end),
receive holding -> ok after 1000 -> error(no_lease) end,
#{active:=2} = ternlo_resource:stats(Input),
Start = erlang:monotonic_time(microsecond),
exit(Borrower,kill),
receive {'DOWN',Ref,process,Borrower,killed} -> ok after 1000 -> error(no_down) end,
Check = fun Poll(0) -> error(cleanup_timeout);
            Poll(N) -> case ternlo_resource:stats(Input) of
                #{active:=0,opened:=5,closed:=5} -> ok;
                _ -> timer:sleep(1), Poll(N-1)
            end end,
ok = Check(400),
Us = erlang:monotonic_time(microsecond)-Start,
true = Us < 1000000,
io:format("PASS killed borrower, two leases reclaimed in ~p us~n",[Us]),
ok = ternlo_rt:revoke(Host,input),
{error,'Unavailable'} = 'demo.resources':load(Input,3),
ok = ternlo_rt:stop(Host),
io:format("PASS revoked file grant on OTP ~s~n",[erlang:system_info(otp_release)]),
halt(0).
