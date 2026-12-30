defmodule Ternlo.DecisionTest do
  use ExUnit.Case

  @source """
  module bench.route

  pub pure fn choose(code: Int, load: Int) -> Option<Int> {
      match code {
          1 if load < 50 => Some(1),
          1 if load >= 90 => Some(2),
          2 => Some(3),
          _ => None,
      }
  }

  pub pure fn checked(code: Int, n: Int) -> Option<Int> {
      match code {
          1 if n != 0 => Some(n),
          2 if 10 / n > 1 => Some(10 / n),
          _ => None,
      }
  }
  """

  test "dispatch agrees with ordered clauses and evaluates only reached guards" do
    run_vm("""
    Ref=fun(1,L) when L<50 -> {some,1};
           (1,L) when L>=90 -> {some,2};
           (2,_) -> {some,3};
           (_,_) -> none end,
    [begin Expected=Ref(C,L),Expected=M:choose(C,L) end ||
        C<-[-1,1,2,3,invalid], L<-[-1,49,50,89,90,1 bsl 100,invalid]],
    none=M:checked(0,0),none=M:checked(1,0),{some,3}=M:checked(1,3),
    none=M:checked(2,10),{some,5}=M:checked(2,2),
    {'EXIT',{badarith,_}}=(catch M:checked(2,0)),
    {'EXIT',{badarith,_}}=(catch M:checked(2,invalid)),
    halt().
    """)
  end

  test "simple comparisons dispatch without continuation functions" do
    no_continuations("choose")
  end

  test "faulting guards can return a terminal constant without a continuation" do
    no_continuations("checked")
  end

  defp no_continuations(name) do
    run_vm("""
    {beam_file,M,_,_,_,Fs}=beam_disasm:file(code:which(M)),
    []=[F || {function,F,_,_,_}<-Fs, lists:prefix("-#{name}/",atom_to_list(F))],
    halt().
    """)
  end

  defp run_vm(body) do
    assert {:ok, artifact} = Ternlo.compile(@source)
    {log, status} = Ternlo.VM.execute([artifact], [], "M='bench.route'," <> body)
    assert status == 0, log
  end
end
