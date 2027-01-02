defmodule Ternlo.PersistentTest do
  use ExUnit.Case

  @counter """
  module durable.counter
  pub persistent actor Counter {
      state total: Int = 0
      snapshot every 3
      apply(amount: Int) { total + amount }
  }
  """

  test "untraced recovery skips trace bookkeeping" do
    {:beam_file, :ternlo_persistent, _, _, _, functions} =
      :beam_disasm.file(:code.which(:ternlo_persistent))

    assert {:function, :replay, 5, _, code} =
             Enum.find(functions, &match?({:function, :replay, 5, _, _}, &1))

    refute Enum.any?(code, &match?({:call, _, {:ternlo_persistent, :mark, _}}, &1))
  end

  test "generated and runtime recovery agree with the trace and independent arithmetic" do
    assert {:ok, artifact} =
             Ternlo.compile(
               @counter <>
                 """
                 pub persistent actor Pair {
                     state sums: (Int, Int) = (4, 0)
                     snapshot every 5
                     apply(n: Int) {
                         let (a, b) = sums
                         (a + n, b + 1)
                     }
                 }
                 """
             )

    run_vm([artifact], [], """
    Length=20000,
    Rows=[{I,I} || I<-lists:seq(1,Length)],
    Sum=fun(N) -> N*(N+1) div 2 end,
    lists:foreach(fun({Fast,Trace,Step,Expected,Every}) ->
      Init=fun() -> Expected(0) end,
      Cases=[
        {none,[],0,{some,Init()}},
        {none,Rows,Length,{some,Expected(Length)}},
        {{some,{15,Expected(15)}},lists:nthtail(15,Rows),Length,{some,Expected(Length)}},
        {{some,{Every,Expected(Every)}},[],Every,{some,Expected(Every)}},
        {{some,{1,Init()}},[],1,none},{{some,{0,Init()}},[],0,none},
        {{some,{15,Init()}},[],14,none},{{some,{15.0,Init()}},[],15,none},
        {bad,[],0,none},{none,[],-1,none},{none,[],0.0,none},
        {none,[{1,1},{3,3}],3,none},{none,[{1,1},{1,1}],2,none},
        {none,[{1.0,1}],1,none},{none,[{1,1}|bad],1,none},
        {none,[bad],1,none},{none,[{1,1}],2,none},{none,[{1,bad}],0,none}
      ],
      lists:foreach(fun({B,R,H,Want}) ->
        Want=Fast(B,R,H),
        Want=ternlo_persistent:recover(Init,Step,Every,B,R,H),
        {Want,Decisions}=Trace(B,R,H),
        {Want,Decisions}=ternlo_persistent:recover_trace(Init,Step,Every,B,R,H)
      end,Cases)
    end,[
      {fun 'durable.counter':counter_recover/3,fun 'durable.counter':counter_recover_trace/3,
       fun(A,N)->A+N end,Sum,3},
      {fun 'durable.counter':pair_recover/3,fun 'durable.counter':pair_recover_trace/3,
       fun({A,B},N)->{A+N,B+1} end,fun(N)->{4+Sum(N),N} end,5}
    ]),halt(0).
    """)
  end

  test "order-sensitive checkpoint replay separates commit, interruption and untrusted state" do
    source = String.replace(@counter, "total + amount", "10 * total + amount")
    assert {:ok, artifact} = Ternlo.compile(source)
    run_vm([artifact], [], File.read!("test/schedules/checkpoints.erl"))
  end

  test "small reducers inline in private replay but keep their public callbacks" do
    assert {:ok, artifact} = Ternlo.compile(@counter)

    run_vm([artifact], [], """
    M='durable.counter',
    {beam_file,M,Exports,_,_,Functions}=beam_disasm:file(code:which(M)),
    false=lists:keymember('$Counter$replay',1,Exports),
    [{function,_,4,_,Code}]=[F || F={function,'$Counter$replay',4,_,_}<-Functions],
    true=lists:keymember('$Counter$apply',1,Exports),
    7=M:'$Counter$apply'(3,4),
    none=M:counter_recover(none,[{2,bad}],2),
    {'EXIT',{badarith,_}}=(catch M:counter_recover(none,[{1,bad}],1)),
    false=lists:member({call,2,{M,'$Counter$apply',2}},Code),
    []=[I || I<-Code, is_tuple(I), lists:member(element(1,I),[call_fun,call_fun2])],
    halt(0).
    """)
  end

  test "large and instrumented reducers retain the callback path" do
    {:ok, ir} = Ternlo.lower(@counter)

    hints = fn module ->
      for {:attribute, _, :compile, {:inline, names}} <- Ternlo.Forms.module(module), do: names
    end

    assert hints.(ir) == [[{{:ternlo_symbol, "$Counter$apply"}, 2}]]
    debug = Enum.map(ir.functions, &Map.put(&1, :breakpoint, true))
    assert hints.(%{ir | functions: debug}) == []

    large =
      String.replace(@counter, "total + amount", "total" <> String.duplicate(" + amount", 100))

    {:ok, big} = Ternlo.lower(large)
    assert hints.(big) == []
  end

  test "native declaration generates checked pure adapters" do
    assert {:ok, a} =
             Ternlo.compile(
               @counter <>
                 """
                 pub pure fn cold() -> Option<Int> {
                     counter_recover(None, [(1, 4), (2, 5)], 2)
                 }
                 """
             )

    assert [%{name: "Counter", persistent: %{snapshot_every: 3, state: "Int", event: "Int"}}] =
             a.manifest.types

    assert Enum.all?(a.manifest.exports, & &1.pure)

    run_vm([a], [], """
    {some,9}='durable.counter':cold(),
    none='durable.counter':counter_snapshot(0,0),
    none='durable.counter':counter_snapshot(2,9),
    {some,{3,10}}='durable.counter':counter_snapshot(3,10),
    Replay=fun 'durable.counter':counter_recover/3,
    {some,0}=Replay(none,[],0),
    {some,14}=Replay({some,{3,10}},[{4,4}],4),
    lists:foreach(fun({Base,Rows,End}) -> none=Replay(Base,Rows,End) end,[
      {none,[],-1}, {none,[{2,1}],2}, {none,[{1,3},{1,2}],2},
      {none,[{1,1}],2}, {none,[{1,2}],0}, {{some,{3,10}},[],2},
      {{some,{2,7}},[],2}, {{some,{0,12}},[],0}
    ]),halt(0).
    """)
  end

  test "reject policy, authority leaks, impure transitions and wrong types before execution" do
    for {before, replacement, code} <- [
          {"every 3", "every 0", "E5006"},
          {"every 3", "every 1000001", "E5006"},
          {"amount: Int", "amount: Grants", "E5005"},
          {"amount: Int", "amount: List<Database>", "E5005"},
          {"total: Int", "total: SupervisorGrant", "E5005"},
          {"total + amount", "true", "E1001"},
          {"Int = 0", "Int = false", "E1001"},
          {"total + amount", "Deadline.after_ms(1)", "E2001"}
        ] do
      assert {:error, [%{code: ^code}]} =
               Ternlo.check(String.replace(@counter, before, replacement))
    end

    for bad <- ["counter_recover(None, [(1, true)], 1)", "counter_snapshot(3, false)"] do
      assert {:error, [%{code: "E1001"}]} = Ternlo.check(@counter <> "fn bad() { #{bad} }")
    end

    assert {:error, [%{code: "E1002"}]} = Ternlo.check(@counter <> "fn counter_snapshot() { () }")
  end

  test "a live actor accepts contiguous committed events only from its owner and restarts from a checkpoint" do
    assert {:ok, a} = Ternlo.compile(@counter)

    run_vm([a], [], """
    Start=fun 'durable.counter':'$Counter$start_link'/3,
    {error,invalid_history}=Start(none,[{2,5}],2),
    {ok,{Pid,Key}=P}=Start(none,[{1,2}],1),
    true=is_reference(Key),
    {error,denied}=ternlo_persistent:committed({Pid,make_ref()},2,100),
    {error,denied}=ternlo_persistent:state({Pid,make_ref()}),
    Parent=self(),
    spawn(fun()-> Parent ! ternlo_persistent:committed(P,2,100) end),
    receive {error,denied} -> ok after 2000 -> error(denial_timeout) end,
    {error,invalid_history}=ternlo_persistent:committed(P,3,9),
    {ok,none}=ternlo_persistent:committed(P,2,4),
    {error,invalid_history}=ternlo_persistent:committed(P,2,4),
    {ok,{some,{3,11}}=Checkpoint}=ternlo_persistent:committed(P,3,5),
    {ok,none}=ternlo_persistent:committed(P,4,7),
    {4,18}=ternlo_persistent:state(P),
    ok=ternlo_persistent:stop(P),
    {ok,Q}=Start(Checkpoint,[{4,7}],4),
    {4,18}=ternlo_persistent:state(Q),
    ok=ternlo_persistent:stop(Q),halt(0).
    """)
  end

  test "compiler-generated arguments are independent of user names" do
    assert {:ok, _} =
             Ternlo.compile(
               @counter <>
                 """
                 pub pure fn events() -> List<(Int, Int)> { [(1, 3)] }
                 pub pure fn value() -> Option<Int> { counter_recover(None, events(), 1) }
                 """
             )
  end

  test "generated locals cannot create a synthetic dependency cycle" do
    assert {:ok, _} =
             Ternlo.check(@counter <> "fn events() { counter_recover(None, [(1, 3)], 1) }")
  end

  test "generated adapters cannot be shadowed by imports" do
    source =
      String.replace(
        @counter,
        "module durable.counter",
        "module durable.counter\nimport other.{counter_recover}"
      )

    assert {:error, "actor.ternlo", [%{code: "E1002"}]} =
             Ternlo.Project.check(%{
               "actor.ternlo" => source,
               "other.ternlo" => "module other\npub pure fn counter_recover() -> Int { 1 }"
             })
  end

  test "normal exit of the trusted owner ends the projection" do
    assert {:ok, a} = Ternlo.compile(@counter)

    run_vm([a], [], """
    Parent=self(),
    Owner=spawn(fun() ->
      {ok,Handle}='durable.counter':'$Counter$start_link'(none,[],0),
      Parent ! {ready,Handle},
      receive finish -> ok end
    end),
    receive {ready,{Pid,_}} ->
      M=monitor(process,Pid),
      Owner ! finish,
      receive {'DOWN',M,process,Pid,_} -> halt(0) after 2000 -> error(orphan) end
    after 2000 -> error(start_timeout) end.
    """)
  end

  @app Path.expand("../../examples/durable/audit", __DIR__)
  test "check reports a persistent actor alongside its three adapters" do
    output = ExUnit.CaptureIO.capture_io(fn -> Mix.Tasks.Ternlo.Check.run([@app]) end)
    assert output =~ "persistent.ternlo (3 functions, 1 actors, 0 supervisors)"
  end

  test "typed warehouse cold replay agrees with each real snapshot plus tail" do
    audit =
      (Path.expand("../measurements/m18/recovery.json", __DIR__)
       |> File.read!()
       |> JSON.decode!())["audit"]

    inputs =
      for s <- audit["snapshots"] do
        d = s["depot"]

        wires =
          for e <- audit["events"], e["depot"] == d do
            JSON.encode!([
              "warehouse.stock",
              1,
              Enum.map(~w(depot seq key worker format phase delta hold_delta), &Map.fetch!(e, &1))
            ])
          end

        {d, Enum.at([57, 99, 105], d - 1), s["seq"], {s["available"], s["held"]}, wires}
      end

    assert Map.has_key?(Ternlo.Artifacts.files(@app), "ternlo_persistent.beam")

    run_vm(Ternlo.CLI.compile(@app), inputs, """
    lists:foreach(fun({Depot,Stock,N,State,Wires}) ->
      End=length(Wires),
      Base=case N of 0 -> none; _ -> {some,{N,State}} end,
      {some,{Stock,0}}='warehouse.audit':recover_persistent(Depot,none,Wires,End),
      {some,{Stock,0}}='warehouse.audit':recover_persistent(Depot,Base,lists:nthtail(N,Wires),End),
      none='warehouse.audit':recover_persistent(Depot,none,[<<"bad">>|Wires],End+1),
      none='warehouse.audit':recover_persistent(4,none,Wires,End),
      Start=fun 'warehouse.stock':'$Stock$start_link'/3,
      {ok,Live}=Start(none,[],0),
      Rows=lists:map(fun(Wire) ->
        {ok,Row}='warehouse.audit':committed(Depot,Wire), Row
      end,Wires),
      Last=lists:foldl(fun({Seq,Change},Previous) ->
        {ok,Candidate}=ternlo_persistent:committed(Live,Seq,Change),
        case Seq rem 3 of
          0 -> {some,{Seq,_}}=Candidate, Candidate;
          _ -> none=Candidate, Previous
        end
      end,none,Rows),
      Base=Last,
      {End,{Stock,0}}=ternlo_persistent:state(Live),
      ok=ternlo_persistent:stop(Live),
      {ok,Restored}=Start(Base,lists:nthtail(N,Rows),End),
      {End,{Stock,0}}=ternlo_persistent:state(Restored),
      ok=ternlo_persistent:stop(Restored)
    end,Input),halt(0).
    """)
  end

  defp run_vm(modules, input, code) do
    {log, status} = Ternlo.VM.execute(modules, input, code)
    assert status == 0, log
  end
end
