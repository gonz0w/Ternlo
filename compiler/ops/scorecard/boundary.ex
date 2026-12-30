defmodule Boundary do
  def plan(p, d, n, a, h)
      when d >= 0 and d <= 3 and n > 0 and n <= 10000 and a >= 0 and h >= 0 and a + h <= 120 do
    case p do
      "debit" ->
        next = if d == 0, do: "done", else: "credit"

        if :"warehouse.transfer".permitted(:Debit, a, h, n),
          do: {:some, {true, a - n, next}},
          else: {:some, {false, a, "rejected"}}

      "credit" when d > 0 ->
        if :"warehouse.transfer".permitted(:Credit, a, h, n),
          do: {:some, {true, a + n, "done"}},
          else: {:some, {false, a, "refund"}}

      "refund" when d > 0 ->
        if :"warehouse.transfer".permitted(:Refund, a, h, n),
          do: {:some, {true, a + n, "compensated"}},
          else: :none

      _ ->
        :none
    end
  end

  def plan(_, _, _, _, _), do: :none

  def recover(base, rows, head) do
    :ternlo_persistent.recover(fn -> {100, 0} end, &step/2, 3, base, rows, head)
  end

  defp step({a, h}, event) do
    {x, y} = :"warehouse.events".deltas(event)
    {a + x, h + y}
  end

  def counter(base, rows, head) do
    :ternlo_persistent.recover(fn -> 0 end, fn a, b -> a + b end, 3, base, rows, head)
  end
end
