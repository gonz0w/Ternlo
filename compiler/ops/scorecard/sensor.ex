defmodule Sensor do
  def alerts(rows) do
    :lists.filtermap(fn {seq, t} ->
      if t >= 300, do: {true, {seq, t - 300}}, else: false
    end, rows)
  end

  def decode(<<1, seq::32, temp::signed-16>>), do: {:some, {seq, temp}}
  def decode(_), do: :none
end
