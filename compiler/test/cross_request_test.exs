Code.require_file("../ops/hosts/cross_request.exs", __DIR__)

defmodule Ternlo.CrossRequestTest do
  use ExUnit.Case, async: true
  alias Ternlo.CrossRequest, as: M

  defp step(s, event, expected, time \\ nil) do
    {reply, next} = M.step(s, time || s.now, event)
    assert reply == expected, inspect(event)
    next
  end

  defp grant(s, caller, action, input, ttl \\ 2000) do
    {{:ok, g}, next} = M.step(s, s.now, {:grant, :owner, caller, action, input, ttl})
    {next, g}
  end

  defp staged do
    {s, g} = grant(M.new(:owner), :a, :issue, :recipient)
    s = s |> step({:begin, :a, g}, :pending) |> step({:commit, :a, g}, :staged)
    {s, g}
  end

  defp delivered do
    {s, g} = staged()
    s = s |> step({:receipt, :a, g}, :committed) |> step({:release, :a, g}, :delivered)
    {s, g}
  end

  defp issued do
    {s, g} = delivered()
    s = s |> step({:ack, :a, g}, :ok) |> step({:exit, :a}, :ok)
    {s, g}
  end

  defp verify(s, caller, input) do
    {s, g} = grant(s, caller, :verify, input)

    s
    |> step({:begin, caller, g}, :pending)
    |> step({:commit, caller, g}, :renewed)
    |> step({:receipt, caller, g}, :committed)
    |> step({:decide, caller, g}, :verified)
    |> step({:exit, caller}, :ok)
  end

  test "A ends before B verifies, then C presents the same evidence with fresh authority" do
    {s, old} = issued()
    input = s.recipient
    assert is_reference(input)

    s =
      s
      |> step({:begin, :b, old}, :denied)
      |> step({:receipt, :b, old}, :denied)
      |> verify(:b, input)
      |> verify(:c, input)

    assert %{writes: 4, deliveries: 1, pending: nil} = s
  end

  test "bind presented evidence once, independently of expected material" do
    {s, _} = issued()
    {foreign, _} = issued()

    for evidence <- [nil, make_ref(), foreign.recipient] do
      {bad, g} = grant(s, :b, :verify, evidence)

      bad =
        bad
        |> step({:begin, :b, g}, :pending)
        |> step({:commit, :b, g}, :denied)
        |> step({:begin, :b, g}, :denied)

      assert bad.writes == 2
    end

    {s, g} = grant(s, :b, :verify, s.recipient)

    %{s | recipient: foreign.recipient}
    |> step({:begin, :b, g}, :pending)
    |> step({:commit, :b, g}, :renewed)
  end

  test "an empty store still has a version, and stale release cannot activate a replacement" do
    {s, old} = grant(M.new(:owner), :old, :issue, :recipient)
    {s, a} = grant(s, :a, :issue, :recipient)

    s =
      s
      |> step({:begin, :a, a}, :pending)
      |> step({:commit, :a, a}, :staged)
      |> step({:receipt, :a, a}, :committed)
      |> step({:revoke, :owner}, :ok)
      |> step({:begin, :old, old}, :denied)

    {s, b} = grant(s, :b, :issue, :recipient)

    s =
      s
      |> step({:begin, :b, b}, :pending)
      |> step({:commit, :b, b}, :staged)
      |> step({:release, :a, a}, :denied)

    assert %{deliveries: 0, writes: 3, row: %{state: :staged}} = s
  end

  test "a stale grant cannot renew after another write to the same generation" do
    {s, _} = issued()
    {s, old} = grant(s, :old, :verify, s.recipient)
    next = s |> verify(:b, s.recipient) |> step({:begin, :old, old}, :denied)
    assert next.row.generation == s.row.generation
    assert next.writes == 3
  end

  test "staging alone cannot deliver, exit discards the candidate" do
    {s, g} = staged()

    s =
      s
      |> step({:release, :a, g}, :denied)
      |> step({:exit, :a}, :ok)
      |> step({:receipt, :a, g}, :denied)
      |> step({:release, :a, g}, :denied)

    assert %{row: nil, recipient: nil, deliveries: 0, writes: 2} = s
  end

  test "lost acknowledgement blocks admission until owner confirms installation exactly once" do
    {s, g} = delivered()

    s =
      s
      |> step({:release, :a, g}, :denied)
      |> step({:exit, :a}, :ok)
      |> step({:grant, :owner, :b, :verify, s.recipient, 100}, :denied)
      |> step({:reconcile, :owner, g}, :ok)
      |> step({:reconcile, :owner, g}, :denied)
      |> verify(:b, s.recipient)

    assert %{writes: 3, deliveries: 1} = s
  end

  defp pending do
    {s, _} = issued()
    {s, g} = grant(s, :b, :verify, s.recipient)
    {step(s, {:begin, :b, g}, :pending), g}
  end

  test "revocation fences both sides of renewal and later use" do
    {s, g} = pending()

    before =
      s
      |> step({:revoke, :owner}, :ok)
      |> step({:commit, :b, g}, :denied)
      |> step({:receipt, :b, g}, :uncommitted)

    assert before.writes == 3

    later =
      s
      |> step({:commit, :b, g}, :renewed)
      |> step({:revoke, :owner}, :ok)
      |> step({:receipt, :b, g}, :committed)
      |> step({:decide, :b, g}, :denied)

    assert later.writes == 4

    for state <- [before, later] do
      {state, c} = grant(state, :c, :verify, s.recipient)
      assert step(state, {:begin, :c, c}, :denied).row == nil
    end
  end

  test "expiry equality, short grant deadlines, clock failure and absolute cap" do
    {s, a} = staged()
    s = s |> step({:receipt, :a, a}, :committed) |> step({:release, :a, a}, :denied, 2000)
    assert s.deliveries == 0
    {s, b} = pending()
    assert step(s, {:commit, :b, b}, :denied, 2000).row == nil

    for time <- [:lost, -1, 10_000] do
      assert step(s, {:commit, :b, b}, :unavailable, time).closed
    end

    {s, _} = issued()
    {s, g} = grant(s, :short, :verify, s.recipient, 10)
    assert step(s, {:begin, :short, g}, :denied, 10).writes == 2

    s =
      Enum.reduce(1..7, s, fn i, state ->
        state |> step(:tick, :ok, i * 1000) |> verify(i, state.recipient)
      end)

    assert s.row.idle == s.row.absolute and s.row.absolute == 8000
    {s, g} = grant(s, :last, :verify, s.recipient)
    s |> step({:begin, :last, g}, :pending) |> step({:commit, :last, g}, :denied, 8000)
  end

  test "store uncertainty closes the domain, known failure never commits or retries" do
    {s, b} = pending()

    failed =
      s
      |> step({:commit, :b, b, :unavailable}, :unavailable)
      |> step({:commit, :b, b}, :denied)

    assert failed.writes == 2

    for {fault, count} <- [unknown_before: 2, unknown_after: 3] do
      lost =
        s
        |> step({:commit, :b, b, fault}, :unknown)
        |> step({:grant, :owner, :c, :verify, s.recipient, 50}, :unavailable)

      assert %{closed: true, writes: ^count, pending: nil, row: nil, recipient: nil} = lost
    end

    {s, a} = grant(M.new(:owner), :a, :issue, :recipient)
    s = s |> step({:begin, :a, a}, :pending) |> step({:commit, :a, a, :no_entropy}, :unavailable)
    assert s.writes == 0
  end

  test "authority, single use, pending work and grant budget are bounded" do
    s =
      M.new(:owner)
      |> step({:grant, :other, :a, :issue, :recipient, 1}, :denied)
      |> step({:grant, :owner, :a, :issue, :recipient, 2001}, :denied)

    {s, a} = grant(s, :a, :issue, :recipient)
    {s, b} = grant(s, :b, :issue, :recipient)

    s =
      s
      |> step({:begin, :b, a}, :denied)
      |> step({:begin, :a, a}, :pending)
      |> step({:begin, :a, a}, :denied)
      |> step({:begin, :b, b}, :denied)
      |> step({:exit, :a}, :ok)
      |> step({:begin, :b, b}, :denied)

    assert s.pending == nil
    s = Enum.reduce(3..32, s, fn i, acc -> elem(grant(acc, i, :issue, :recipient), 0) end)
    step(s, {:grant, :owner, 33, :issue, :recipient, 10}, :denied)
  end

  test "the store holds only a verifier, and acknowledgement still requires issuer exit" do
    {s, g} = delivered()
    s = step(s, {:ack, :a, g}, :ok)
    step(s, {:grant, :owner, :b, :verify, s.recipient, 50}, :denied)
    assert s.row.verifier != s.recipient
    s = step(s, {:exit, :a}, :ok)
    {s, b} = grant(s, :b, :verify, s.row.verifier)
    s |> step({:begin, :b, b}, :pending) |> step({:commit, :b, b}, :denied)
  end

  test "activation store failure never causes duplicate installation" do
    {s, g} = staged()
    s = step(s, {:receipt, :a, g}, :committed)

    for {fault, count} <- [unknown_before: 0, unknown_after: 1] do
      lost = step(s, {:release, :a, g, fault}, :unknown)
      assert lost.closed and lost.deliveries == count and lost.writes == 1 + count
      step(lost, {:release, :a, g}, :unavailable)
    end

    failed =
      s
      |> step({:release, :a, g, :unavailable}, :unavailable)
      |> step({:release, :a, g}, :denied)

    assert failed.row == nil and failed.deliveries == 0
  end

  test "owner loss discards state and a restart cannot accept the old grant or presentation" do
    {s, b} = pending()
    lost = step(s, {:exit, :owner}, :ok)
    assert lost.closed and lost.ops == %{} and lost.row == nil
    {fresh, _} = issued()
    fresh = step(fresh, {:commit, :b, b}, :denied)
    {fresh, c} = grant(fresh, :c, :verify, s.recipient)
    fresh |> step({:begin, :c, c}, :pending) |> step({:commit, :c, c}, :denied)
  end
end
