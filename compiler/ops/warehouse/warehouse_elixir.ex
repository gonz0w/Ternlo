defmodule WarehouseElixir do
  def plan(p, d, n, a, h)
      when d >= 0 and d <= 3 and n > 0 and n <= 10000 and a >= 0 and h >= 0 and a + h <= 120 do
    case p do
      "debit" when a < n -> {:some, {false, a, "rejected"}}
      "debit" when d == 0 -> {:some, {true, a - n, "done"}}
      "debit" -> {:some, {true, a - n, "credit"}}
      "credit" when d > 0 and a + h + n <= 120 -> {:some, {true, a + n, "done"}}
      "credit" when d > 0 -> {:some, {false, a, "refund"}}
      "refund" when d > 0 and h >= n -> {:some, {true, a + n, "compensated"}}
      _ -> :none
    end
  end

  def plan(_, _, _, _, _), do: :none

  def recover(:none, rows, head) when is_integer(head) and head >= 0,
    do: replay(0, {100, 0}, rows, head)

  def recover({:some, {n, s}}, rows, head)
      when is_integer(head) and is_integer(n) and n > 0 and rem(n, 3) == 0 and n <= head,
      do: replay(n, s, rows, head)

  def recover(_, _, _), do: :none

  defp replay(n, s, [], n), do: {:some, s}

  defp replay(n, {a, h}, [{seq, e} | tail], head) when seq == n + 1 and seq <= head do
    {x, y} = delta(e)
    replay(seq, {a + x, h + y}, tail, head)
  end

  defp replay(_, _, _, _), do: :none

  defp delta({:Debit, u}), do: {-u, 0}
  defp delta({:Credit, u}), do: {u, 0}
  defp delta({:Reserve, u}), do: {-u, u}
  defp delta({:Refund, u}), do: {u, -u}
  defp delta({:Release, u}), do: {0, -u}
end
