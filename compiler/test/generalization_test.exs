defmodule Ternlo.GeneralizationTest do
  use ExUnit.Case, async: true
  alias Ternlo.{CLI, Project, VM}

  @actor """
  module mailbox
  pub actor Box {
      state size: Int = 0
      on Add(n: Int) { next(size + n) }
      ask Full(maximum: Int) -> Bool { reply(size >= maximum, size) }
  }
  """
  @examples Path.expand("../../examples", __DIR__)

  test "a second protocol gets checked send and ask without a runtime case for Box" do
    source =
      @actor <>
        """
        pub fn submit(peer: Remote<Box>, d: Deadline) -> Bool ! CallError {
            peer.send(Add(42))?
            peer.ask(Full(40), d)?
        }
        """

    assert {:ok, entries} = Project.check(%{"mailbox" => source})
    assert {:ok, modules} = Project.compile(entries)

    {log, code} =
      VM.execute(modules, [], """
      Peer=fun(<<"Add">>,[42],publish)->put(size,42),{ok,unit};
              (<<"Full">>,[Max],{deadline,_})->{ok,get(size)>=Max} end,
      {ok,true}=mailbox:submit(Peer,ternlo_rt:deadline(500)),halt(0).
      """)

    assert code == 0, log
  end

  test "remote protocols cannot invent messages or change their mode or types" do
    for call <- ["send(Full(4))", "send(Add(false))", "ask(Read(), d)", "ask(Add(4), d)"] do
      assert {:error, [%{code: code}]} =
               Ternlo.check(@actor <> "fn f(x: Remote<Box>, d: Deadline) { x.#{call} }")

      assert code in ["E5002", "E1001"]
    end

    assert {:error, [%{code: "E5002"}]} = Ternlo.check(@actor <> "fn f(x: Remote<Int>) { x }")
  end

  test "parallel callbacks start together, share the deadline and preserve input order" do
    parent = self()
    limit = :ternlo_rt.deadline(2000)

    job = fn index ->
      fn d ->
        send(parent, {:started, index, self(), d})

        receive do
          :done -> {:ok, index}
        end
      end
    end

    t = Task.async(fn -> :ternlo_parallel.run([job.(1), job.(2)], limit) end)
    assert_receive {:started, 1, one, ^limit}, 1000
    assert_receive {:started, 2, two, ^limit}, 1000
    send(two, :done)
    send(one, :done)
    assert Task.await(t) == {:ok, [1, 2]}
    assert {:error, :Denied} = :ternlo_parallel.run([fn _ -> {:error, :Denied} end], limit)
  end

  test "typed plans check against the service schema before they enter a catalog" do
    project = Path.join(@examples, "mature")
    plan = Ternlo.Planner.plan(project, Path.join(@examples, "plans"))
    query = Ternlo.SQL.parse(plan, Ternlo.SQL.load(project))
    assert query.params == ["bigint", "bigint", "boolean"]
    assert query.results == ["bigint", "text?"]
    assert query.sql =~ "alert = $3"
    assert query.sql =~ "limit 16"
  end

  test "bundled modules run as Ternlo and cannot be shadowed" do
    apps = CLI.compile(Path.join(@examples, "plans"), :test)
    assert length(apps) == 4
    assert {_, 0} = Ternlo.TestRunner.run(apps)

    assert {:error, "fake", _} =
             Project.check(%{"fake" => "module std.query\npub fn fake() { 1 }"})
  end

  @tag :tmp_dir
  test "release compatibility checks the OTP target and refuses duplicate declarations", %{
    tmp_dir: dir
  } do
    [a, b] =
      for name <- ["a", "b"] do
        path = Path.join(dir, name)
        File.mkdir!(path)
        path
      end

    write = fn path, otp, items ->
      File.write!(
        Path.join(path, "stock.ternlo.json"),
        JSON.encode!(%{format: 1, module: "stock", exports: items, types: [], otp: otp})
      )
    end

    f = %{name: "reserve"}
    write.(a, "29", [f])
    write.(b, "30", [f])
    assert_raise Mix.Error, ~r/C1701/, fn -> Ternlo.Compatibility.check(a, b) end
    write.(b, "29", [f, f])
    assert_raise Mix.Error, ~r/C1603/, fn -> Ternlo.Compatibility.check(a, b) end
  end

  test "deterministic fault replay against the actual supervised warehouse actor" do
    modules = CLI.compile(Path.join(@examples, "warehouse/src"))

    {log, code} =
      VM.execute(modules, [], """
      H=ternlo_rt:open([supervisor,output]),
      {ok,{'Grants',G,_,_,_}}=ternlo_rt:grants(H),
      {ok,Tree}='warehouse.stock':boot(G),
      Resolve=fun()->ternlo_rt:resolve(Tree,<<"stock">>) end,
      {ok,First}=Resolve(),
      Reserve=fun(A,N)->ternlo_rt:ask(A,<<"Reserve">>,[N],ternlo_rt:deadline(1000)) end,
      {ok,98}=Reserve(First,2),
      {ok,-1}=Reserve(First,999),
      {ok,96}=Reserve(First,2),
      {instance,_,_,Pid,_}=First,
      Ref=monitor(process,Pid),exit(Pid,kill),
      receive {'DOWN',Ref,process,Pid,_}->ok after 1000->error(timeout) end,
      Wait=fun Again(0)->error(no_restart);
               Again(N)->case Resolve() of
                 {ok,New} when New=/=First -> New;
                 _->timer:sleep(10),Again(N-1)
               end
           end,
      Replacement=Wait(100),
      {ok,97}=Reserve(Replacement,3),
      ternlo_rt:stop(H),halt(0).
      """)

    assert code == 0, log
  end

  test "constant branches are checked before elimination" do
    good = "module demo\npub fn value() -> Int { if false { 3 } else { 8 } }"
    assert {:ok, [entry]} = Project.check(%{"demo" => good})
    assert {:ok, ir} = Ternlo.IR.lower(entry.checked, entry.source)
    refute inspect(ir.functions) =~ ":branch"
    assert {:error, _, _} = Project.check(%{"demo" => String.replace(good, "3", "true")})
  end
end
