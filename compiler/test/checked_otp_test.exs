Code.require_file("../ops/hosts/checked_otp.exs", __DIR__)

defmodule Ternlo.CheckedOTPTest do
  use ExUnit.Case, async: true
  alias Ternlo.CheckedOTP, as: Host
  alias Ternlo.OTPBroker, as: B

  test "one timely matching report and clean shutdown are both required" do
    ok = {:ok, :unit}
    assert Host.decision(:committed, :committed, ok, 9, 10) == :verified

    for t <- [10, 11] do
      assert Host.decision(:committed, :committed, ok, t, 10) == :committed_undelivered
    end

    for result <- [:malformed, {:error, :Unavailable}] do
      assert Host.decision(:committed, :committed, result, 8, 10) == :committed_undelivered
    end

    assert Host.decision(:cancelled, :committed, ok, 8, 10) == :committed_undelivered
    assert Host.decision(:committed, :uncommitted, ok, 8, 10) != :verified
    assert Host.finish(:verified, false) == :committed_undelivered
    assert Host.finish(:verified, true) == :verified
    assert Host.finish(:unknown, true) == :unknown
  end

  test "lost confirmation stays unknown, including after an ambiguous prepare" do
    for reply <- [:unavailable, :denied, :committed, :timeout],
        receipt <- [:unavailable, :denied] do
      assert Host.decision(reply, receipt, {:ok, :unit}, 1, 2) == :unknown
    end

    for reason <- [:expired, :cancelled, :denied, :rejected] do
      assert Host.decision(reason, :uncommitted, {:error, :Rejected}, 1, 2) == :denied
    end

    assert Host.decision(:busy, :uncommitted, {:error, :Unavailable}, 1, 2) == :unavailable
  end

  # Only scripted processes participate here. The real runner has no test controls.
  test "watchdog separates lost reports and lost shutdown after a confirmed renewal" do
    for failure <- [:runner, :provider, :blocked] do
      guard = self()
      tag = make_ref()

      {owner, m} =
        spawn_monitor(fn ->
          children = for _ <- 1..3, do: spawn_link(fn -> Process.sleep(:infinity) end)
          [b, p, runner] = children
          send(guard, {tag, :ready, b, p, runner})

          receive do
            {^tag, :start} ->
              case failure do
                :runner ->
                  Process.exit(runner, :kill)

                :provider ->
                  send(guard, {tag, :decision, :verified})
                  Process.exit(p, :kill)

                :blocked ->
                  send(guard, {tag, :decision, :verified})
              end

              Process.sleep(:infinity)
          end
        end)

      result = Host.await_shutdown(owner, m, tag, System.monotonic_time(:millisecond) + 300)
      expected = if failure == :runner, do: :unknown, else: :committed_undelivered
      assert result == expected
      refute Process.alive?(owner)
    end
  end

  test "a queued grant cannot renew its budget when the broker handles it" do
    {:ok, b} = B.open()
    now = System.monotonic_time(:millisecond)
    assert B.grant_until(b, self(), :verify, now) == :expired
    assert B.grant_until(b, self(), :verify, now + 10_000) == :denied
    assert :ok = B.close(b)
  end

  test "graceful shutdown requires an available drained domain and its owner" do
    {:ok, b} = B.open()
    {:links, [p]} = Process.info(b, :links)
    assert Task.await(Task.async(fn -> B.finish(b) end)) == :denied
    ref = Process.monitor(p)
    Process.exit(p, :kill)
    assert_receive {:DOWN, ^ref, :process, ^p, :killed}
    assert B.finish(b) == :unavailable
    assert :ok == B.close(b)
  end

  test "live verification commit survives cancellation and provider loss without authorizing delivery" do
    {:ok, b} = B.open()
    {:links, [p]} = Process.info(b, :links)
    {:ok, issue} = B.grant(b, self(), :issue, 2000)
    :pending = B.prepare(b, issue, :a, :issue)
    assert_receive {:outcome, ^issue, :committed}, 1500
    :delivered = B.release(b, issue)
    assert_receive :drained, 1000
    {:ok, r} = B.grant(b, self(), :verify, 2000)
    g = make_ref()
    Process.put(:otp_verify_slot, {g, b, r, System.monotonic_time(:millisecond) + 2000})
    assert Host.verify(g) == {:ok, :unit}
    assert {^g, ^r, :committed} = Process.delete(:otp_observation)
    assert B.fence(b, r, :cancel) == :denied
    assert Host.verify(g) == {:error, :Rejected}
    assert_receive :drained, 1000
    assert %{reads: 2, writes: 2} = B.stats(b)
    Process.exit(p, :kill)
    assert_receive :domain_lost, 1000
    assert B.receipt(b, r) == :committed
    assert B.finish(b) == :unavailable
    :ok = B.close(b)
  end

  test "an outstanding drain cannot be mistaken for a clean shutdown" do
    {:ok, b} = B.open()
    {:links, [p]} = Process.info(b, :links)
    :ok = :sys.suspend(p)

    try do
      {:ok, r} = B.grant(b, self(), :issue, 2000)
      :pending = B.prepare(b, r, :a, :issue)
      assert B.finish(b) == :unavailable
      :ok = B.fence(b, r, :cancel)
      assert B.receipt(b, r) == :uncommitted
      assert B.finish(b) == :unavailable
    after
      :sys.resume(p)
    end

    assert_receive :drained, 1000
    assert :ok = B.finish(b)
  end

  test "a missing, foreign, expired or repeated argument cannot start work" do
    {:ok, b} = B.open()
    {:ok, r} = B.grant(b, self(), :verify, 2000)
    now = System.monotonic_time(:millisecond)
    g = make_ref()
    assert Host.verify(g) == {:error, :Rejected}

    for {given, until} <- [{make_ref(), now + 1000}, {g, now}] do
      Process.put(:otp_verify_slot, {g, b, r, until})
      assert Host.verify(given) == {:error, :Rejected}
      assert Host.verify(g) == {:error, :Rejected}
      assert Process.get(:otp_verify_slot) == nil
    end

    assert %{reads: 0, writes: 0} = B.stats(b)
    assert :ok = B.close(b)
  end
end

# Script completion and drain messages only against an isolated domain model.
defmodule Ternlo.CheckedRenewalModelTest do
  use ExUnit.Case, async: true
  alias Ternlo.OTPDomain, as: Domain
  defp call(s, t, event), do: Domain.step(s, t, {:call, self(), event})

  setup do
    key = make_ref()
    s = Domain.new(self(), self(), key, 0)
    {{:ok, old}, s} = call(s, 0, {:grant_until, self(), :verify, 500})
    {{:ok, issue}, s} = call(s, 0, {:grant_until, self(), :issue, 500})
    {:pending, s} = call(s, 0, {:prepare, issue, :a, :issue})
    assert_receive {:work, ^key, job, :issue, nil}
    {:ok, s} = Domain.step(s, 1, {:done, key, job, :issue, :staged})
    assert_receive {:prune, ^key, tag, ^job, [_]}
    drain = {:drained, key, tag, job, 1}
    {:ok, s} = Domain.step(s, 2, drain)
    {:delivered, s} = call(s, 3, {:release, issue})
    {:denied, s} = call(s, 4, {:prepare, old, :a, :verify})
    {{:ok, r}, s} = call(s, 90, {:grant_until, self(), :verify, 100})
    assert s.ops[r].until == 100
    {:denied, s} = call(s, 90, {:prepare, r, :b, :verify})
    {:denied, s} = call(s, 90, {:prepare, r, :a, :rotate})
    {:pending, s} = call(s, 90, {:prepare, r, :a, :verify})
    assert_receive {:work, ^key, verify, :verify, _}
    %{s: s, r: r, done: {:done, key, verify, :verify, :verified}, old_drain: drain}
  end

  test "only the current drain confirms the one committed idle renewal", %{
    s: s,
    r: r,
    done: done,
    old_drain: old
  } do
    {:ok, s} = Domain.step(s, 99, done)
    assert s.session.idle == 2099
    assert s.writes == 2
    {_, s} = Domain.step(s, 99, done)
    {_, s} = Domain.step(s, 99, old)
    assert s.drain != nil and s.writes == 2
    {:committed, s} = call(s, 100, {:receipt, r})
    {:denied, s} = call(s, 100, {:prepare, r, :a, :verify})
    {_, s} = Domain.step(s, 1099, :tick)
    refute s.available
    assert {:committed, _} = call(s, 1099, {:receipt, r})
  end

  test "cancellation and deadline equality each fence a late completion", %{
    s: s,
    r: r,
    done: done
  } do
    for action <- [:cancel, :expire] do
      {_, stopped} =
        case action do
          :cancel -> call(s, 99, {:fence, r, :cancel})
          :expire -> Domain.step(s, 100, :tick)
        end

      {_, final} = Domain.step(stopped, 100, done)
      assert final.writes == 1 and final.session.idle == s.session.idle
      assert {:uncommitted, _} = call(final, 100, {:receipt, r})
    end
  end
end
