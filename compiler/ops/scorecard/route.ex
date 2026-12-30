defmodule Route do
  def choose(1, load) when load < 50, do: {:some, 1}
  def choose(1, load) when load >= 90, do: {:some, 2}
  def choose(2, _), do: {:some, 3}
  def choose(_, _), do: :none
end
