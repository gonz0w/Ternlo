defmodule Ternlo.PredicateTest do
  use ExUnit.Case

  @source """
  module bench.admission
  pure fn fits(a: Int, b: Int) -> Bool {
      a >= 0 && b >= 0 && a + b <= 120
  }
  pure fn divides(n: Int) -> Bool { 10 / n > 1 }
  pub pure fn admit(a: Int, b: Int) -> Bool { fits(a, b) }
  pub pure fn eager(n: Int) -> Bool { fits(-1, 10 / n) }
  pub pure fn skip(n: Int) -> Bool { n != 0 && divides(n) }
  """

  test "only eligible private functions are requested and debugging suppresses inlining" do
    {:ok, ir} = Ternlo.lower(@source)

    hints = fn module ->
      for {:attribute, _, :compile, {:inline, names}} <- Ternlo.Forms.module(module), do: names
    end

    assert hints.(ir) == [[{{:ternlo_symbol, "fits"}, 2}]]
    [first | rest] = ir.functions
    assert hints.(%{ir | functions: [Map.put(first, :breakpoint, true) | rest]}) == []

    for key <- [:callback, :public, :test] do
      assert hints.(%{ir | functions: [Map.put(first, key, true) | rest]}) == []
    end

    assert hints.(%{ir | functions: [%{first | pure: false} | rest]}) == []
  end

  test "a small private predicate disappears without changing evaluation or exports" do
    assert {:ok, artifact} = Ternlo.compile(@source)

    {log, status} =
      Ternlo.VM.execute([artifact], [], """
      M='bench.admission',
      [begin Expected=A>=0 andalso B>=0 andalso A+B=<120, Expected=M:admit(A,B) end
       || A<-[-1,0,60,120,121,1 bsl 90], B<-[-1,0,60,120,121]],
      false=M:admit(-1,invalid), {'EXIT',{badarith,_}}=(catch M:admit(0,invalid)),
      {'EXIT',{badarith,_}}=(catch M:eager(0)), false=M:skip(0),true=M:skip(2),
      false=erlang:function_exported(M,fits,2),
      {beam_file,M,_,_,_,Fs}=beam_disasm:file(code:which(M)),
      Names=[F || {function,F,_,_,_}<-Fs],
      true=lists:member(divides,Names), false=lists:member(fits,Names), halt().
      """)

    assert status == 0, log
  end
end
