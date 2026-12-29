defmodule Ternlo.Planner do
  @moduledoc "Explicit offline execution of a first-party pure plan. Never run during package resolution."
  @runner """
  Parent=self(),
  {Pid,Ref}=spawn_opt(fun() ->
      {ok,J}=ternlo_json:encode(apply(Atom(Input),plan,[])),
      true=iolist_size(J)=<16384,
      Parent!{self(),J}
  end,[monitor,{max_heap_size,\#{size=>500000,kill=>true,error_logger=>false}}]),
  receive
    {Pid,BytesOut}->io:put_chars(BytesOut),halt(0);
    {'DOWN',Ref,process,Pid,_}->halt(1)
  after 3000 -> halt(1)
  end.
  """
  def plan(project, source) do
    schema = Ternlo.SQL.load(project)
    modules = Ternlo.CLI.compile(source)

    names =
      for a <- modules,
          f <- a.ir.functions,
          f.name == "plan" and f.public and f.pure and f.params == [] and f.result == "Json",
          do: a.name

    with [name] <- names,
         {bytes, 0} <- Ternlo.VM.execute(modules, name, @runner),
         {:ok, plan} <- JSON.decode(bytes) do
      Ternlo.SQL.select(schema, plan)
      Ternlo.Metadata.encode(plan)
    else
      _ -> Mix.raise("Q1701 expected one successful pub pure fn plan() -> Json")
    end
  end

  def profile(root) do
    {check_us, entries} = :timer.tc(fn -> Ternlo.CLI.check(root) end)
    {compile_us, result} = :timer.tc(fn -> Ternlo.Project.compile(entries) end)

    case result do
      {:ok, modules} ->
        rows =
          for a <- modules,
              do: %{
                module: a.name,
                functions: length(a.ir.functions),
                beam_bytes: byte_size(a.beam),
                forms_bytes: :erlang.external_size(Ternlo.Forms.module(a.ir))
              }

        Ternlo.Metadata.encode(%{check_us: check_us, compile_us: compile_us, modules: rows})

      _ ->
        Mix.raise("P1701 compilation failed")
    end
  end
end
