%% Only in a disposable VM. Delay delivery at a relay, never in the runtime.
logger:set_primary_config(level, emergency),
Host = ternlo_rt:open([supervisor,output]),
{ok,{'Grants',Sup,_,_,_}} = ternlo_rt:grants(Host),
{ok,Tree} = 'app.counter':launch(Sup),
Resolve = fun() -> ternlo_rt:resolve(Tree,<<"counter">>) end,
Read = fun(Client) -> ternlo_rt:ask(Client,<<"Read">>,[],ternlo_rt:deadline(2000)) end,
{ok,Old={instance,_,_,Pid,_}} = Resolve(),
{ok,unit} = ternlo_rt:publish(Old,<<"Add">>,[7]),
{ok,7} = Read(Old),

%% The relay holds an actual read result. Use ordinary OTP request aliases
%% for the two client calls, with a barrier before releasing either reply.
Parent = self(),
Relay = spawn_link(fun() ->
    receive {'$gen_call',First,{read,A}} ->
        {ok,7} = Previous = Read(A),
        Parent ! held,
        receive {'$gen_call',Second,{read,B}} ->
            gen_server:reply(First, Previous),
            gen_server:reply(Second, Read(B)),
            Parent ! sent
        after 5000 -> error(no_second_request) end
    after 2000 -> error(no_first_request) end
end),
Request = gen_server:send_request(Relay,{read,Old}),
receive held -> ok after 3000 -> error(no_read) end,
Monitor = monitor(process,Pid),
exit(Pid,kill),
receive {'DOWN',Monitor,process,Pid,_} -> ok after 2000 -> error(no_exit) end,
{error,'Unavailable'} = Read(Old),
{error,'Unavailable'} = ternlo_rt:publish(Old,<<"Add">>,[9]),
Wait = fun Loop(0) -> error(no_restart);
           Loop(N) ->
               case Resolve() of
                   {ok,New={instance,_,_,NewPid,_}} when NewPid =/= Pid -> New;
                   {error,'Unavailable'} -> timer:sleep(5), Loop(N-1)
               end
       end,
Fresh = Wait(400),
timeout = gen_server:receive_response(Request,0),
{ok,Fresh} = Resolve(),
Next = gen_server:send_request(Relay,{read,Fresh}),
{reply,{ok,0}} = gen_server:receive_response(Next,3000),
receive sent -> ok after 2000 -> error(no_delivery) end,
receive {_,{ok,7}} -> error(stale_reply_leaked) after 0 -> ok end,
ok = ternlo_rt:stop(Host),
io:format("old=7 new=0 stale=unavailable~n"),
halt(0).
