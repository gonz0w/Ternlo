defmodule Ternlo.TestRunner do
  @moduledoc "Explicit execution of first-party tests on a fresh OTP VM."
  @runner """
  Tests = Input,
  Run = fun({Mod, Test}) ->
    {Pid, Ref} = spawn_monitor(fun() ->
      try apply(Atom(Mod), Atom(Test), []) of
        unit -> ok;
        _ -> exit(failed)
      catch
        error:{property,Seed,I,X} -> io:format("property seed=~p trial=~p input=~p~n",[Seed,I,X]), exit(failed);
        error:{schedule,Trace} -> io:format("schedule ~w~n",[Trace]),exit(failed);
        _:_ -> exit(failed)
      end
    end),
    Status = receive
      {'DOWN', Ref, process, Pid, normal} -> pass;
      {'DOWN', Ref, process, Pid, _} -> fail
    after 5000 -> exit(Pid, kill), timeout
    end,
    io:format("~p ~s.~s~n", [Status, Mod, Test]),
    Status
  end,
  case lists:all(fun(S) -> S =:= pass end, lists:map(Run, Tests)) of
    true -> halt(0);
    false -> halt(1)
  end.
  """

  def run(artifacts) do
    tests = for a <- artifacts, name <- a.manifest.tests, do: {a.name, name}

    Ternlo.VM.execute(artifacts, tests, @runner)
  end
end
