defmodule Ternlo.SagaTest do
  use ExUnit.Case
  @src Path.expand("../../examples/durable/saga", __DIR__)

  test "transfer keys, step ordering and retries are checked against committed history" do
    run("""
    R={'Request',1,1,2,7}, D='Debit', C='Credit', F='Refund',
    lists:foreach(fun(Bad) ->
      'Invalid'=M:deliver(B,Bad,D), none=M:retry(B,Bad)
    end,[{'Request',0,1,2,7},{'Request',1,0,2,7},{'Request',1,1,4,7},
         {'Request',1,1,1,7},{'Request',1,1,2,0},{'Request',1,1,2,10001}]),
    {some,D}=M:retry(B,R),
    'OutOfOrder'=M:deliver(B,R,C),
    'OutOfOrder'=M:deliver(B,R,F),
    {'Applied',Held}=M:deliver(B,R,D),
    {some,C}=M:retry(Held,R),
    {'Duplicate','Crediting'}=M:deliver(Held,R,D),
    'OutOfOrder'=M:deliver(Held,R,F),
    lists:foreach(fun(Other) ->
      'Conflict'=M:deliver(Held,Other,C), none=M:retry(Held,Other)
    end,[{'Request',1,3,2,7},{'Request',1,1,3,7},{'Request',1,1,2,8}]),
    {'Applied',Done}=M:deliver(Held,R,C),
    none=M:retry(Done,R),
    {'Duplicate','Done'}=M:deliver(Done,R,D),
    {'Duplicate','Done'}=M:deliver(Done,R,C),
    'OutOfOrder'=M:deliver(Done,R,F),
    {some,Done}=M:recover([{1,R,D},{2,R,C}],2),
    none=M:recover([{1,R,D},{2,R,D}],2),
    none=M:recover([{1,R,D},{2,R,F}],2),
    none=M:recover([{1,R,D}],2),
    none=M:recover([{1,R,D}],0),
    none=M:recover([],-1),
    none=M:recover([{1,R,D},{3,R,C}],2),
    none=M:recover([{2,R,D},{1,R,C}],2),
    none=M:recover([{1,R,D},{1,R,C}],2),
    none=M:balance(B,0), none=M:balance(B,4),
    none=M:recover([{1,R,C}],1),
    none=M:recover([{1,R,D},{2,{'Request',1,1,2,8},C}],2),
    ok
    """)
  end

  test "interleaved debits reserve refund capacity and a refused credit is compensated once" do
    run("""
    A={'Request',1,1,2,25}, Back={'Request',2,3,1,21}, Short={'Request',3,1,3,76},
    {'Applied',H}=M:deliver(B,A,'Debit'),
    {'Applied',H2}=M:deliver(H,Back,'Debit'),
    {'Applied',H3}=M:deliver(H2,Short,'Debit'),
    {some,'Rejected'}=M:status(H3,3),
    {'Duplicate','Rejected'}=M:deliver(H3,Short,'Debit'),
    'OutOfOrder'=M:deliver(H3,Short,'Credit'),
    'OutOfOrder'=M:deliver(H3,Short,'Refund'),
    {'Applied',R}=M:deliver(H3,Back,'Credit'),
    {some,'Refund'}=M:retry(R,Back),
    {'Duplicate','Refunding'}=M:deliver(R,Back,'Credit'),
    {'Applied',R2}=M:deliver(R,A,'Credit'),
    {'Applied',R3}=M:deliver(R2,A,'Refund'),
    {'Applied',Final}=M:deliver(R3,Back,'Refund'),
    none=M:retry(Final,Back),
    {'Duplicate','Compensated'}=M:deliver(Final,Back,'Refund'),
    {'Duplicate','Compensated'}=M:deliver(Final,Back,'Credit'),
    {'Duplicate','Compensated'}=M:deliver(Final,A,'Debit'),
    lists:foreach(fun(Book) ->
      Stock=[At(Book,I)||I<-[1,2,3]],
      300=lists:sum([X+Y||{X,Y}<-Stock]),
      true=lists:all(fun({X,Y})-> X>=0 andalso Y>=0 andalso X+Y=<120 end,Stock)
    end,[B,H,H2,H3,R,R2,R3,Final]),
    [{100,0},{100,0},{100,0}]=[At(Final,I)||I<-[1,2,3]],
    ok
    """)
  end

  test "recover either side of each commit and retry under reordered acknowledgements" do
    run(File.read!("test/schedules/saga.erl"))
  end

  test "all routes conserve stock at the capacity and availability boundaries" do
    run("""
    lists:foreach(fun({I,J,N}) ->
      Req={'Request',1,I,J,N},
      {'Applied',After}=M:deliver(B,Req,'Debit'),
      {some,After}=M:recover([{1,Req,'Debit'}],1),
      case N of
        101 -> {some,'Rejected'}=M:status(After,1);
        _ ->
          {A,N}=At(After,I), 100=A+N,
          {'Applied',Decided}=M:deliver(After,Req,'Credit'),
          if N=<20 ->
             {A,0}=At(Decided,I),
             {T,0}=At(Decided,J), T=100+N;
          true ->
             {'Applied',Refunded}=M:deliver(Decided,Req,'Refund'),
             {100,0}=At(Refunded,I),
             {100,0}=At(Refunded,J)
          end
      end
    end,[{I,J,N}||I<-[1,2,3],J<-[1,2,3],I=/=J,N<-[1,20,21,100,101]]),
    ok
    """)
  end

  test "typed clients resume with a step and cannot submit a phase as a step" do
    source = """
    module client
    import warehouse.transfer as t

    pub pure fn resume() -> Option<t.Step> {
        let r = t.Request(key: 1, source: 1, destination: 2, units: 7)
        match t.recover([(1, r, t.Debit)], 1) {
            Some(book) => t.retry(book, r),
            None => None,
        }
    }
    """

    files = %{"transfer.ternlo" => File.read!(Path.join(@src, "transfer.ternlo"))}
    assert {:ok, entries} = Ternlo.Project.check(Map.put(files, "client.ternlo", source))
    assert {:ok, modules} = Ternlo.Project.compile(entries)
    {log, status} = Ternlo.VM.execute(modules, [], "{some,'Credit'}=client:resume(),halt(0).")
    assert status == 0, log
    invalid = String.replace(source, "t.Debit", "t.Done")

    assert {:error, "client.ternlo", [%{code: "E1001"} | _]} =
             Ternlo.Project.check(Map.put(files, "client.ternlo", invalid))
  end

  defp run(code) do
    modules = Ternlo.CLI.compile(@src)

    {log, status} =
      Ternlo.VM.execute(
        modules,
        [],
        "M='warehouse.transfer', B=M:empty(), At=fun(X,I0)->{some,V}=M:balance(X,I0),V end, " <>
          code <> ",halt(0)."
      )

    assert status == 0, log
  end
end
