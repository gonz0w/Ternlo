defmodule Ternlo.MailboxTest do
  use ExUnit.Case
  @app Path.expand("../../examples/mailbox", __DIR__)

  test "checked Ternlo receipt rules reject invalid times and stale attempts" do
    src = "module probe\nimport std.mailbox\n"
    assert {:ok, entries} = Ternlo.Project.check(%{"probe.ternlo" => src})
    assert {:ok, modules} = Ternlo.Project.compile(entries)

    run_vm(modules, [], """
    M='std.mailbox',
    Pending={'Pending',100},
    none=M:claim(Pending,99,10),
    none=M:claim(Pending,100,0),
    none=M:claim(Pending,9223372036854775807,1),
    {some,{'Leased',1,110}=First}=M:claim(Pending,100,10),
    none=M:cancel(First),
    none=M:ack(First,1,110),
    none=M:claim(First,109,10),
    {some,{'Leased',2,120}=Second}=M:claim(First,110,10),
    none=M:ack(Second,1,111),
    {some,{'Acknowledged',2}=Done}=M:ack(Second,2,119),
    {some,Done}=M:ack(Done,2,999),
    none=M:claim(Done,999,10),
    {some,'Cancelled'}=M:cancel(Pending),
    none=M:claim('Cancelled',999,10),
    halt(0).
    """)
  end

  @tag :mailbox_pg
  test "PostgreSQL persists schedules and receipts across consumer and VM loss" do
    modules = Ternlo.CLI.compile(Path.join(@app, "src"))

    {:ok, :mailbox_store, beam} =
      :compile.file(String.to_charlist(Path.join(@app, "mailbox_store.erl")), [
        :binary,
        :warnings_as_errors,
        :report
      ])

    socket = postgres()

    setup = """
    {Socket,Beam}=Input,
    {module,mailbox_store}=code:load_binary(mailbox_store,"mailbox_store.erl",Beam),
    M=mailbox_store,
    {ok,Pool}=ternlo_db:start_link(binary_to_list(Socket),4),
    Box=M:open(Pool,1),
    Other=M:open(Pool,2),
    """

    run_vm(
      modules,
      {socket, beam},
      setup <>
        """
        {error,missing}=M:cancel(Box,7),
        {error,missing}=M:ack(Box,7,1,1),
        {error,invalid}=M:schedule(Box,0,<<"bad">>,0),
        {error,invalid}=M:schedule(Box,7,<<"bad">>,-1),
        {error,invalid}=M:schedule(Box,7,<<0>>,0),
        {error,invalid}=M:schedule(Box,7,<<255>>,0),
        {error,invalid}=M:schedule(Box,7,binary:copy(<<"x">>,4097),0),
        {error,invalid}=M:poll(Box,0,0),
        {error,invalid}=M:poll(Box,9223372036854775807,1),
        Edge=M:open(Pool,3),
        Max=9223372036854775807,
        Last=Max-1,
        {error,invalid}=M:schedule(Edge,1,<<"limit">>,Max),
        {ok,{'Pending',Last}}=M:schedule(Edge,1,<<"limit">>,Last),
        {ok,{'Pending',100}}=M:schedule(Box,7,<<"reserve">>,100),
        {ok,{'Pending',100}}=M:schedule(Box,7,<<"reserve">>,100),
        {error,conflict}=M:schedule(Box,7,<<"release">>,100),
        {error,conflict}=M:schedule(Box,7,<<"reserve">>,101),
        {ok,{'Pending',100}}=M:schedule(Other,7,<<"other">>,100),
        {ok,'Cancelled'}=M:cancel(Other,7),
        {ok,'Cancelled'}=M:cancel(Other,7),
        {ok,none}=M:poll(Box,99,10),
        halt(0).
        """
    )

    run_vm(
      modules,
      {socket, beam},
      setup <>
        """
        {ok,none}=M:poll(Other,100,10),
        {ok,'Cancelled'}=M:schedule(Other,7,<<"other">>,100),
        Parent=self(),
        logger:set_primary_config(level,emergency),
        Host=ternlo_rt:open([supervisor,output]),
        {ok,{'Grants',Sup,_,_,_}}=ternlo_rt:grants(Host),
        Delivery='warehouse.delivery',
        {ok,Tree}=Delivery:boot(Sup),
        Crash=fun() ->
            {ok,{instance,_,_,Pid,_}}=ternlo_rt:resolve(Tree,<<"consumer">>),
            Ref=monitor(process,Pid),
            exit(Pid,kill),
            receive {'DOWN',Ref,process,Pid,killed} -> ok after 2000 -> error(no_crash) end,
            Wait=fun Retry(0) -> error(no_restart);
                    Retry(N) ->
                      case ternlo_rt:resolve(Tree,<<"consumer">>) of
                        {ok,{instance,_,_,New,_}} when New=/=Pid -> ok;
                        _ -> receive after 5 -> Retry(N-1) end
                      end
                 end,
            Wait(400)
        end,
        {ok,{Id,Body,1,110}}=M:poll(Box,100,10),
        {ok,{some,{7,-1}}}=Delivery:deliver(Tree,Id,Body,ternlo_rt:deadline(1000)),
        ok=Crash(),
        {error,claimed}=M:cancel(Box,7),
        {ok,none}=M:poll(Box,109,10),
        {error,stale}=M:ack(Box,7,1,110),
        {error,claimed}=M:cancel(Box,7),
        Workers=[spawn(fun()-> receive go -> Parent ! {self(),M:poll(Box,110,10)} end end)
            || _ <- lists:seq(1,2)],
        [P ! go || P <- Workers],
        Replies=[receive {P,R} -> R after 5000 -> error(timeout) end || P <- Workers],
        [{ok,none},{ok,{7,<<"reserve">>,2,120}}]=lists:sort(Replies),
        {error,stale}=M:ack(Box,7,1,111),
        {ok,{'Leased',2,120}}=M:schedule(Box,7,<<"reserve">>,100),
        {ok,{some,{7,-1}}}=Delivery:deliver(Tree,Id,Body,ternlo_rt:deadline(1000)),
        {ok,{'Acknowledged',2}}=M:ack(Box,7,2,119),
        ok=Crash(),
        {ok,none}=M:poll(Box,120,10),
        ok=ternlo_rt:stop(Host),
        halt(0).
        """
    )

    run_vm(
      modules,
      {socket, beam},
      setup <>
        """
        {ok,{'Acknowledged',2}}=M:schedule(Box,7,<<"reserve">>,100),
        {ok,{'Acknowledged',2}}=M:ack(Box,7,2,999),
        {error,stale}=M:ack(Box,7,1,999),
        {error,claimed}=M:cancel(Box,7),
        {ok,none}=M:poll(Box,999,10),
        {ok,none}=M:poll(Other,999,10),
        {ok,_}=M:schedule(Box,10,<<"b">>,2000),
        {ok,_}=M:schedule(Box,9,<<"a">>,2000),
        {ok,{9,<<"a">>,1,2010}}=M:poll(Box,2000,10),
        {ok,{10,<<"b">>,1,2010}}=M:poll(Box,2000,10),
        {ok,_}=M:schedule(Other,11,<<"race">>,0),
        Parent=self(),
        Poll=spawn(fun()->receive go -> Parent ! {poll,M:poll(Other,2000,10)} end end),
        Cancel=spawn(fun()->receive go -> Parent ! {cancel,M:cancel(Other,11)} end end),
        Poll ! go, Cancel ! go,
        P=receive {poll,Response} -> Response after 5000 -> error(poll_timeout) end,
        C=receive {cancel,Reply} -> Reply after 5000 -> error(cancel_timeout) end,
        case {P,C} of
          {{ok,none},{ok,'Cancelled'}} -> {ok,none}=M:poll(Other,2010,10);
          {{ok,{11,<<"race">>,1,2010}},{error,claimed}} -> ok
        end,
        Edge=M:open(Pool,3),
        Max=9223372036854775807,
        Last=Max-1,
        {ok,{1,<<"limit">>,1,Max}}=M:poll(Edge,Last,1),
        {ok,{'Acknowledged',1}}=M:ack(Edge,1,1,Last),
        halt(0).
        """
    )
  end

  defp run_vm(modules, input, code) do
    {log, status} = Ternlo.VM.execute(modules, input, code)
    assert status == 0, log
  end

  defp postgres do
    {path, 0} = System.cmd("pg_config", ["--bindir"])
    bin = String.trim(path)
    dir = Path.join("/tmp", "ternlo-mail-" <> Base.encode16(:crypto.strong_rand_bytes(12)))
    File.mkdir!(dir)
    File.chmod!(dir, 0o700)
    data = Path.join(dir, "pg")

    cmd = fn name, args ->
      {log, status} = System.cmd(Path.join(bin, name), args, stderr_to_stdout: true)
      assert status == 0, log
    end

    on_exit(fn ->
      if File.exists?(Path.join(data, "postmaster.pid")),
        do: cmd.("pg_ctl", ["-D", data, "-m", "fast", "-w", "stop"])

      File.rm_rf!(dir)
    end)

    cmd.("initdb", [
      "-D",
      data,
      "-U",
      "ternlo_owner",
      "--auth-local=trust",
      "--auth-host=reject",
      "--locale=C",
      "--encoding=UTF8"
    ])

    cmd.("pg_ctl", [
      "-D",
      data,
      "-l",
      Path.join(dir, "server.log"),
      "-o",
      "-c listen_addresses='' -k #{dir} -p 55439",
      "-w",
      "start"
    ])

    cmd.("psql", [
      "-X",
      "-h",
      dir,
      "-p",
      "55439",
      "-U",
      "ternlo_owner",
      "-d",
      "postgres",
      "-v",
      "ON_ERROR_STOP=1",
      "-c",
      "CREATE ROLE ternlo_app LOGIN",
      "-f",
      Path.join(@app, "mailbox.sql")
    ])

    Path.join(dir, ".s.PGSQL.55439")
  end
end
