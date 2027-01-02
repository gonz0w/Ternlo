defmodule Conformance do
  @moduledoc "Bounded grammar and oracle independent of Ternlo parsing and code generation."

  def corpus(seed) do
    state = :rand.seed_s(:exsss, {seed, 204, 1})

    Enum.map_reduce(1..12, state, fn i, state ->
      {left, state} = tree(state, rem(i, 3) + 1)
      {right, state} = tree(state, rem(i + 1, 3) + 1)
      term = {left, right}
      {{term, invalidate(term)}, state}
    end)
    |> elem(0)
  end

  defp tree(state, 0) do
    {n, state} = :rand.uniform_s(10, state)
    {n - 1, state}
  end

  defp tree(state, depth) do
    {a, state} = tree(state, depth - 1)
    {b, state} = tree(state, depth - 1)
    {{a, b}, state}
  end

  defp invalidate({a, b}), do: {invalidate(a), b}
  defp invalidate(n) when is_integer(n), do: true

  def render({a, b}), do: "delta(#{render(a)}, #{render(b)})"
  def render(n), do: to_string(n)

  def tokens({a, b}, pos) do
    comma = pos + 6 + byte_size(render(a))
    close = comma + 2 + byte_size(render(b))

    [{:name, "delta", pos, pos + 5}, {:symbol, "(", pos + 5, pos + 6}] ++
      tokens(a, pos + 6) ++
      [{:symbol, ",", comma, comma + 1}] ++
      tokens(b, comma + 2) ++ [{:symbol, ")", close, close + 1}]
  end

  def tokens(term, pos) do
    text = render(term)
    kind = if is_integer(term), do: :int, else: :keyword
    [{kind, text, pos, pos + byte_size(text)}]
  end

  def eval(n) when is_integer(n), do: {n, []}

  def eval({a, b}) do
    {x, first} = eval(a)
    {y, second} = eval(b)
    {x - y, first ++ second ++ [{x, y}]}
  end

  def shrink(term, fails?) do
    unless fails?.(term), do: raise(ArgumentError, "initial case does not fail")
    reduce(term, fails?)
  end

  defp reduce(term, fails?) do
    case Enum.find(smaller(term), fails?) do
      nil -> term
      next -> reduce(next, fails?)
    end
  end

  defp smaller({a, b}) do
    [a, b] ++ Enum.map(smaller(a), &{&1, b}) ++ Enum.map(smaller(b), &{a, &1})
  end

  defp smaller(n) when is_integer(n) and n > 0, do: [0]
  defp smaller(_), do: []
end
