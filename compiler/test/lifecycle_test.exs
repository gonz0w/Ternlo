Code.require_file("../ops/hosts/lifecycle.exs", __DIR__)

defmodule Ternlo.LifecycleTest do
  use ExUnit.Case, async: true
  alias Ternlo.Lifecycle, as: L

  @tag :live_store
  test "queued process mutation rechecks the deadline at execution" do
    {:process, pid} = store = L.open(:process)
    start = System.monotonic_time(:millisecond)
    {_, id} = plan(store, :issue)
    :ok = :sys.suspend(pid)

    try do
      until = System.monotonic_time(:millisecond) + 50
      request = :gen_server.send_request(pid, {:live, start, until, self(), {:commit, id}})
      assert System.monotonic_time(:millisecond) < until
      Process.sleep(55)
      :ok = :sys.resume(pid)
      assert {:reply, :denied} = :gen_server.receive_response(request, 1000)
      assert_state(store, :empty, 0, 0)
      assert L.outcome(store, id, :commit) == nil
      {_, other} = plan(store, :issue)
      assert {:pending, _} = L.step(store, {:live, start, start + 2000, self(), {:commit, other}})
    after
      :sys.resume(pid)
      L.close(store)
    end
  end

  for backend <- [:immutable, :process] do
    @tag :live_store
    test "live activation denies an expired request on #{backend}" do
      store = L.open(unquote(backend))

      try do
        {s, id} = plan(store, :issue)
        s = step(s, {:commit, id}, :pending)
        now = System.monotonic_time(:millisecond)
        s = step(s, {:live, now - 2000, now, self(), {:activate, id}}, :denied)
        assert_state(s, :empty, 2, 0)
        assert L.outcome(s, id, :commit) == :pending
      after
        L.close(store)
      end
    end
  end

  defp step(s, event, expected) do
    {result, next} = L.step(s, event)
    assert result == expected, inspect(event)
    next
  end

  defp plan(s, action, evidence \\ nil) do
    {{:ok, id}, s} = L.step(s, {:plan, action, evidence})
    {s, id}
  end

  defp assert_state(s, status, writes, installs) do
    v = L.view(s)
    assert v.status == status
    assert v.writes == writes
    assert v.installations == installs
    v
  end

  defp deliver(s, id) do
    s = step(s, {:activate, id}, :installed)
    {{:collected, marker}, s} = L.step(s, {:collect, id})
    {s, marker}
  end

  defp issued(s) do
    {s, id} = plan(s, :issue)
    s = step(s, {:commit, id}, :pending)
    deliver(s, id)
  end

  for backend <- [:immutable, :process] do
    describe Atom.to_string(backend) do
      setup do
        s = L.open(unquote(backend))
        on_exit(fn -> L.close(s) end)
        %{store: s}
      end

      test "issue, rotate, reject stale evidence, renew and logout", %{store: s} do
        empty = assert_state(s, :empty, 0, 0)
        {s, a} = plan(s, :issue)
        s = step(s, {:commit, a}, :pending)
        first = assert_state(s, :pending, 1, 0)
        refute first.version == empty.version
        s = step(s, {:activate, a}, :installed)
        active = assert_state(s, :active, 2, 1)
        refute first.version == active.version
        {{:collected, old}, s} = L.step(s, {:collect, a})
        assert L.view(s).version == active.version
        s = step(s, {:collect, a}, :denied)
        {s, b} = plan(s, :rotate, old)
        s = step(s, {:commit, b}, :pending)
        candidate = assert_state(s, :pending, 3, 1)
        assert candidate.family == active.family
        refute candidate.generation == active.generation
        assert candidate.absolute == active.absolute
        {s, current} = deliver(s, b)
        refute old == current
        new = assert_state(s, :active, 4, 2)
        assert new.generation == candidate.generation
        {s, c} = plan(s, :renew, old)
        s = step(s, {:commit, c}, :denied)
        assert L.view(s).version == new.version
        {s, d} = plan(s, :renew, current)
        s = step(s, {:commit, d}, :renewed)
        renewed = assert_state(s, :active, 5, 2)
        assert renewed.generation == new.generation
        refute renewed.version == new.version
        {s, e} = plan(s, :logout, current)
        s = step(s, {:commit, e}, :invalidated)
        last = assert_state(s, :empty, 6, 2)
        refute last.version == empty.version
        {s, f} = plan(s, :renew, current)
        s = step(s, {:commit, f}, :denied)
        assert_state(s, :empty, 6, 2)
      end

      test "family revocation follows rotation and renewal but cannot cross reissuance", %{
        store: s
      } do
        {s, old} = issued(s)
        family = L.view(s).family
        {s, revoke} = plan(s, :revoke, family)
        {s, delayed} = plan(s, :revoke, family)
        {s, rotation} = plan(s, :rotate, old)
        {s, new} = deliver(step(s, {:commit, rotation}, :pending), rotation)
        {s, renew} = plan(s, :renew, new)
        s = s |> step({:commit, renew}, :renewed) |> step({:commit, revoke}, :invalidated)
        assert_state(s, :empty, 6, 2)
        {s, _} = issued(s)
        refute L.view(s).family == family
        s = step(s, {:commit, delayed}, :denied)
        assert_state(s, :active, 8, 3)
      end

      test "revocation or expiry fences collection without erasing installation history", %{
        store: s
      } do
        {s, a} = plan(s, :issue)
        s = s |> step({:commit, a}, :pending) |> step({:activate, a}, :installed)
        {s, revoke} = plan(s, :revoke, L.view(s).family)
        s = s |> step({:commit, revoke}, :invalidated) |> step({:collect, a}, :denied)
        assert L.outcome(s, a, :activate) == :installed
        {s, b} = plan(s, :issue)

        s =
          s
          |> step({:commit, b}, :pending)
          |> step({:activate, b}, :installed)
          |> step({:time, 2000}, :ok)
          |> step({:collect, b}, :denied)

        assert L.outcome(s, b, :activate) == :installed
        assert_state(s, :empty, 6, 2)
      end

      test "authority and deadlines are checked after preparation", %{store: s} do
        {s, old} = issued(s)
        {s, rotation} = plan(s, :rotate, old)
        {s, logout} = plan(s, :logout, old)
        s = s |> step({:commit, logout}, :invalidated) |> step({:commit, rotation}, :denied)
        {s, current} = issued(s)
        {s, renew} = plan(s, :renew, current)
        s = s |> step({:time, 2000}, :ok) |> step({:commit, renew}, :denied)
        assert_state(s, :empty, 6, 2)
      end

      test "a committed replacement can be abandoned only once, never rolled back", %{store: s} do
        {s, old} = issued(s)
        {s, bad} = plan(s, :rotate, old)
        s = step(s, {:commit, bad, :unavailable}, :unavailable)
        assert_state(s, :active, 2, 1)
        {s, b} = plan(s, :rotate, old)
        s = step(s, {:commit, b}, :pending)
        {s, c} = plan(s, :renew, old)

        s =
          s
          |> step({:commit, c}, :denied)
          |> step({:abandon, b}, :abandoned)
          |> step({:activate, b}, :denied)

        {s, _} = issued(s)
        s = step(s, {:abandon, b}, :denied)
        assert_state(s, :active, 6, 2)
      end

      test "an unknown installation quarantines the store and only its own phase can resolve it",
           %{store: s} do
        {s, a} = plan(s, :issue)
        s = s |> step({:commit, a}, :pending) |> step({:activate, a, :lost_after}, :unknown)
        assert L.outcome(s, a, :commit) == :pending

        s =
          s
          |> step({:lookup, a, :commit}, :denied)
          |> step({:activate, a}, :quarantined)
          |> step({:collect, a}, :quarantined)
          |> step({:lookup, a, :activate}, :installed)
          |> step({:activate, a}, :denied)

        s = step(s, {:collect, a, :lost_after}, :unknown)
        s = s |> step({:lookup, a, :collect}, :collected) |> step({:collect, a}, :denied)
        assert_state(s, :active, 2, 1)
        assert L.outcome(s, a, :activate) == :installed
      end

      test "missing outcome discards the domain without retry", %{store: s} do
        {s, a} = plan(s, :issue)

        s =
          s
          |> step({:commit, a, :lost_before}, :unknown)
          |> step({:commit, a}, :quarantined)
          |> step({:lookup, a, :commit}, :unknown)
          |> step({:commit, a}, :closed)

        assert_state(s, :closed, 0, 0)
      end

      test "versioned absence and restart prevent stale commands", %{store: s} do
        {s, stale} = plan(s, :issue)
        {s, marker} = issued(s)
        {s, logout} = plan(s, :logout, marker)
        s = s |> step({:commit, logout}, :invalidated) |> step({:commit, stale}, :denied)
        assert_state(s, :empty, 3, 1)
        {s, old} = plan(s, :issue)
        fresh = L.open(unquote(backend))
        on_exit(fn -> L.close(fresh) end)
        refute L.view(fresh).domain == L.view(s).domain
        fresh = step(fresh, {:commit, old}, :denied)
        assert_state(fresh, :empty, 0, 0)
      end

      test "only the owner can target the family, including a pending replacement", %{store: s} do
        {s, marker} = issued(s)
        family = L.view(s).family

        assert :denied ==
                 Task.async(fn -> elem(L.step(s, {:plan, :revoke, family}), 0) end)
                 |> Task.await()

        {s, revoke} = plan(s, :revoke, family)
        {s, b} = plan(s, :rotate, marker)

        s =
          s
          |> step({:commit, b}, :pending)
          |> step({:commit, revoke}, :invalidated)
          |> step({:activate, b}, :denied)

        assert_state(s, :empty, 4, 1)
      end

      test "rotation beats queued logout and stale abandonment cannot affect a later candidate",
           %{store: s} do
        {s, marker} = issued(s)
        {s, old} = plan(s, :logout, marker)
        {s, b} = plan(s, :rotate, marker)
        s = s |> step({:commit, b}, :pending) |> step({:commit, old}, :denied)
        {s, current} = deliver(s, b)
        {s, next} = plan(s, :rotate, current)
        s = s |> step({:commit, next}, :pending) |> step({:abandon, b}, :denied)
        assert_state(s, :pending, 5, 2)
        {s, _} = deliver(s, next)
        assert_state(s, :active, 6, 3)
      end

      test "loss after activation cannot pause expiry while awaiting the outcome", %{store: s} do
        {s, a} = plan(s, :issue)

        s =
          s
          |> step({:commit, a}, :pending)
          |> step({:activate, a, :lost_after}, :unknown)
          |> step({:time, 2000}, :ok)
          |> step({:lookup, a, :activate}, :installed)
          |> step({:collect, a}, :denied)

        assert_state(s, :empty, 3, 1)
      end

      test "lost replacement reply cannot resurrect the prior generation", %{store: s} do
        {s, marker} = issued(s)
        {s, b} = plan(s, :rotate, marker)

        s =
          s
          |> step({:commit, b, :lost_after}, :unknown)
          |> step({:lookup, b, :commit}, :pending)
          |> step({:commit, b}, :denied)
          |> step({:abandon, b}, :abandoned)

        assert L.outcome(s, b, :commit) == :pending
        assert L.outcome(s, b, :abandon) == :abandoned
        {s, old} = plan(s, :renew, marker)
        s = step(s, {:commit, old}, :denied)
        assert_state(s, :empty, 4, 1)
      end

      test "rotation preserves absolute lifetime even after repeated renewal", %{store: s} do
        {s, marker} = issued(s)

        s =
          Enum.reduce(1..7, s, fn i, state ->
            state = step(state, {:time, i * 1000}, :ok)
            {state, op} = plan(state, :renew, marker)
            step(state, {:commit, op}, :renewed)
          end)

        {s, b} = plan(s, :rotate, marker)
        {s, new} = deliver(step(s, {:commit, b}, :pending), b)
        assert %{idle: 8000, absolute: 8000} = assert_state(s, :active, 11, 2)
        {s, d} = plan(s, :renew, new)
        s = s |> step({:time, 8000}, :ok) |> step({:commit, d}, :denied)
        assert_state(s, :empty, 12, 2)
      end

      test "operation deadline can expire independently of row eligibility", %{store: s} do
        {s, a} = plan(s, :issue)
        s = step(s, {:time, 2000}, :ok) |> step({:commit, a}, :denied)
        assert_state(s, :empty, 0, 0)
        s = step(s, {:time, 1999}, :unavailable)
        assert_state(s, :closed, 0, 0)
      end

      test "operation history is bounded even after denials", %{store: s} do
        s =
          Enum.reduce(1..32, s, fn _, state ->
            {state, id} = plan(state, :renew, nil)
            step(state, {:commit, id}, :denied)
          end)

        s = step(s, {:plan, :issue, nil}, :denied)
        assert_state(s, :empty, 0, 0)
      end

      test "lost commit and lost installation replies can never substitute for each other", %{
        store: s
      } do
        {s, a} = plan(s, :issue)

        s =
          s
          |> step({:commit, a, :lost_after}, :unknown)
          |> step({:lookup, a, :activate}, :denied)
          |> step({:lookup, a, :commit}, :pending)
          |> step({:activate, a, :lost_before}, :unknown)
          |> step({:lookup, a, :activate}, :unknown)

        assert_state(s, :closed, 1, 0)
      end

      test "lookup failure ends quarantine without inferring rollback", %{store: s} do
        {s, evidence} = issued(s)
        {s, logout} = plan(s, :logout, evidence)

        s =
          s
          |> step({:commit, logout, :lost_after}, :unknown)
          |> step({:lookup, logout, :commit, :unavailable}, :unknown)
          |> step({:commit, logout}, :closed)

        assert_state(s, :closed, 3, 1)
      end

      test "lost logout confirmation remains authoritative after deletion", %{store: s} do
        {s, current} = issued(s)
        {s, out} = plan(s, :logout, current)

        s =
          s
          |> step({:commit, out, :lost_after}, :unknown)
          |> step({:lookup, out, :commit}, :invalidated)
          |> step({:commit, out}, :denied)

        {s, _} = issued(s)
        assert L.outcome(s, out, :commit) == :invalidated
        assert_state(s, :active, 5, 2)
      end

      test "unavailable installation never restores an old generation", %{store: s} do
        {s, old} = issued(s)
        {s, b} = plan(s, :rotate, old)

        s =
          s
          |> step({:commit, b}, :pending)
          |> step({:activate, b, :unavailable}, :unavailable)
          |> step({:activate, b}, :denied)
          |> step({:abandon, b}, :abandoned)

        {s, c} = plan(s, :renew, old)
        assert_state(step(s, {:commit, c}, :denied), :empty, 4, 1)
      end

      test "quarantine after lost collection cannot redeliver a presentation", %{store: s} do
        {s, a} = plan(s, :issue)

        s =
          s
          |> step({:commit, a}, :pending)
          |> step({:activate, a}, :installed)
          |> step({:collect, a, :lost_before}, :unknown)
          |> step({:collect, a}, :quarantined)
          |> step({:lookup, a, :collect}, :unknown)

        assert_state(s, :closed, 2, 1)
      end

      test "renewal invalidates stale rotation even within the same family", %{store: s} do
        {s, old} = issued(s)
        {s, b} = plan(s, :rotate, old)
        {s, d} = plan(s, :renew, old)
        s = s |> step({:commit, d}, :renewed) |> step({:commit, b}, :denied)
        assert_state(s, :active, 3, 1)
      end
    end
  end
end
