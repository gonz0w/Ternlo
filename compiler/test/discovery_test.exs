defmodule Ternlo.DiscoveryTest do
  use ExUnit.Case
  alias :ternlo_discovery, as: D

  test "generated trace reproduces recovery and reports only accepted positions and decisions" do
    src = """
    module inventory
    pub persistent actor Count {
        state n: Int = 0
        snapshot every 3
        apply(delta: Int) { n + delta }
    }
    pub pure fn example() -> (Option<Int>, List<(Int, String)>) {
        count_recover_trace(None, [(1, 98765)], 1)
    }
    """

    assert {:ok, a} = Ternlo.compile(src)

    {log, status} =
      Ternlo.VM.execute([a], [], ~S"""
      T=fun inventory:count_recover_trace/3,
      First=[{0,<<"initial">>},{1,<<"applied">>}],
      {{some,98765},First}=inventory:example(),
      {{some,9},First}=T(none,[{1,9}],1),
      {{some,9},[{3,<<"snapshot">>},{4,<<"applied">>}]}=T({some,{3,7}},[{4,2}],4),
      {none,[{0,<<"invalid_snapshot">>}]}=T({some,{2,98765}},[],2),
      {none,[{0,<<"invalid_head">>}]}=T(none,[],-1),
      Bad=First++[{1,<<"invalid_sequence">>}],
      {none,Bad}=T(none,[{1,98765},{3,98765}],3),
      {none,Bad}=T(none,[{1,98765}],2),
      {none,Bad}=T(none,[{1,98765},{1,98765}],2),
      halt(0).
      """)

    assert status == 0, log
  end

  test "compiled remote calls rediscover each time and preserve the original deadline" do
    assert {:ok, a} =
             Ternlo.compile("""
             module client
             pub actor Box {
                 state size: Int = 0
                 on Add(n: Int) { next(size + n) }
                 ask Total() -> Int { reply(size, size) }
             }
             pub fn submit(peer: Remote<Box>, d: Deadline) -> Int ! CallError {
                 peer.send(Add(42))?
                 peer.ask(Total(), d)?
             }
             """)

    {log, status} =
      Ternlo.VM.execute([a], [], ~S"""
      M=ternlo_discovery,
      Name = <<"box">>,
      Routes=fun() -> get(routes) end,
      put(routes,#{Name=>{2,7}}),
      Exports=#{Name=>M:bind(7,self())},
      D=ternlo_rt:deadline(5000),
      X=fun(2,Request,Limit) ->
          Dispatch=fun(_, {<<"Add">>,[N]}) when Limit=:=publish -> put(size,N),{ok,unit};
                      (_, {<<"Total">>,[]}) when Limit=:=D -> {ok,get(size)} end,
          M:serve(Exports,Request,Dispatch)
      end,
      Peer=M:remote(Name,Routes,X),
      {ok,42}=client:submit(Peer,D),
      put(routes,#{}),
      {error,'Unavailable'}=client:submit(Peer,D),
      put(routes,#{Name=>{2,8}}),
      {error,'Unavailable'}=client:submit(Peer,D),
      halt(0).
      """)

    assert status == 0, log
  end

  test "warehouse probe checks replay and discovery across its closed wire protocol" do
    modules = Ternlo.CLI.compile(Path.expand("../../examples/durable/audit", __DIR__))
    path = Path.expand("../ops/hosts/discovery_probe.erl", __DIR__)

    assert {:ok, :discovery_probe, beam} =
             :compile.file(String.to_charlist(path), [:binary, :warnings_as_errors, :report])

    {log, status} =
      Ternlo.VM.execute(modules, beam, """
      {module,discovery_probe}=code:load_binary(discovery_probe,"probe.erl",Input),
      ok=discovery_probe:local(),
      halt(0).
      """)

    assert status == 0, log
  end

  test "only the named live instance can serve a single discovery ticket" do
    name = "stock"
    routes = %{name => {2, 7}}

    dispatch = fn pid, :read ->
      assert pid == self()
      {:ok, 42}
    end

    transport = fn exports -> fn 2, req -> D.serve(exports, req, dispatch) end end
    export = D.bind(7, self())
    live = transport.(%{name => export})
    assert {:error, :missing} = D.lookup(%{}, name, live)
    assert {:error, :missing} = D.lookup(routes, name, transport.(%{}))
    assert {:error, :stale} = D.lookup(%{name => {2, 8}}, name, live)
    down = fn _, _ -> exit(:closed) end
    assert {:error, :unavailable} = D.lookup(routes, name, down)

    for replacement <- [
          transport.(%{name => D.bind(7, self())}),
          transport.(%{name => D.bind(8, self())})
        ] do
      {:ok, t} = D.lookup(routes, name, live)
      assert {:error, :stale} = D.call(routes, t, :read, replacement)
    end

    {:ok, t} = D.lookup(routes, name, live)
    assert {:error, :stale} = D.call(%{name => {3, 8}}, t, :read, live)
    {:ok, t} = D.lookup(routes, name, live)
    assert {:error, :unavailable} = D.call(routes, t, :read, down)
    assert {:error, :stale} = D.call(routes, t, :read, live)
    {:ok, fresh} = D.lookup(routes, name, live)
    assert {:ok, 42} = D.call(routes, fresh, :read, live)
    assert {:error, :stale} = D.call(routes, fresh, :read, live)

    {pid, ref} =
      spawn_monitor(fn ->
        receive do
          :stop -> :ok
        end
      end)

    dying = transport.(%{name => D.bind(7, pid)})
    {:ok, t} = D.lookup(routes, name, dying)
    send(pid, :stop)
    assert_receive {:DOWN, ^ref, :process, ^pid, :normal}
    assert {:error, :missing} = D.call(routes, t, :read, dying)
    assert {:error, :missing} = D.lookup(routes, name, dying)
  end
end
