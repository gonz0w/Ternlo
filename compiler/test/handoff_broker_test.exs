Code.require_file("../ops/hosts/live_handoff.exs", __DIR__)

defmodule Ternlo.HandoffBrokerTest do
  use ExUnit.Case, async: true

  test "live stage separates the verifier slot from the recipient slot" do
    key = make_ref()
    {:ok, p} = Ternlo.OTPProvider.start_link(key)
    expected = make_ref()
    source = make_ref()
    send(p, {:work, key, expected, :issue, {:handoff, source}})
    assert_receive {:done, ^key, ^expected, :issue, :staged}, 1000

    for {input, result} <- [
          {nil, :rejected},
          {expected, :rejected},
          {make_ref(), :rejected},
          {source, :verified}
        ] do
      job = make_ref()
      send(p, {:work, key, job, :verify_handoff, {expected, input}})
      assert_receive {:done, ^key, ^job, :verify_handoff, ^result}, 1000
    end

    GenServer.stop(p)
  end

  alias Ternlo.HandoffBroker, as: B
  defp until, do: System.monotonic_time(:millisecond) + 2000

  test "caller-bound receipts and one delivery survive normal issuer exit" do
    {:ok, b} = B.open()
    owner = self()

    a =
      Task.async(fn ->
        receive do
          {:issue, op} ->
            :staged = B.invoke(b, op, :issue)
            send(owner, {:ready, self()})

            receive do
              :release ->
                :committed = B.receipt(b, op)
                :delivered = B.release(b, op)
                :denied = B.release(b, op)
            end
        end
      end)

    {:ok, op} = B.grant(b, a.pid, :issue, :recipient, until())
    send(a.pid, {:issue, op})
    assert_receive {:ready, _}, 1500
    assert B.receipt(b, op) == :denied
    assert B.release(b, op) == :denied
    send(a.pid, :release)
    Task.await(a)
    assert {:ok, evidence} = B.collect(b, op)
    assert is_reference(evidence)
    assert :denied = B.collect(b, op)
    assert %{writes: 2, deliveries: 1, drains: 1} = B.stats(b)
    assert :ok = B.finish(b)
  end

  defp issue(b, release) do
    task =
      Task.async(fn ->
        receive do
          {:run, op} ->
            :staged = B.invoke(b, op, :issue)
            :committed = B.receipt(b, op)
            if release, do: :delivered = B.release(b, op)
        end
      end)

    ref = Process.monitor(task.pid)
    {:ok, op} = B.grant(b, task.pid, :issue, :recipient, until())
    send(task.pid, {:run, op})
    Task.await(task)
    assert_receive {:DOWN, ^ref, :process, _, :normal}
    op
  end

  test "issuer loss before release retires material and revocation drains both slots" do
    {:ok, b} = B.open()
    lost = issue(b, false)
    assert :denied = B.collect(b, lost)
    assert %{writes: 2, active: false, deliveries: 0, drains: 2} = B.stats(b)
    {:ok, old} = B.collect(b, issue(b, true))
    assert :ok = B.revoke(b)
    assert %{active: false, drains: 4} = B.stats(b)
    {:ok, new} = B.collect(b, issue(b, true))
    refute old == new

    for {input, result} <- [{old, :denied}, {new, :renewed}] do
      t =
        Task.async(fn ->
          receive do
            {:run, g} -> B.invoke(b, g, :verify)
          end
        end)

      {:ok, g} = B.grant(b, t.pid, :verify, input, until())
      send(t.pid, {:run, g})
      assert Task.await(t) == result
    end

    assert %{writes: 8, deliveries: 2, drains: 7} = B.stats(b)
    assert :ok = B.finish(b)
  end

  test "provider loss on either side of delivery cannot yield a successful shutdown" do
    for phase <- [:before, :after] do
      {:ok, b} = B.open()
      {:links, [provider]} = Process.info(b, :links)
      monitor = Process.monitor(b)
      if phase == :after, do: {:ok, _} = B.collect(b, issue(b, true))
      Process.exit(provider, :kill)
      assert_receive {:DOWN, ^monitor, :process, ^b, _}, 1000
      assert :unknown = B.finish(b)
    end
  end

  test "watchdog distinguishes setup loss, interrupted submission and confirmed but lost delivery" do
    for {phase, expected} <- [
          ready_only: :unavailable,
          setup: :unavailable,
          submitted: :unknown,
          confirmed: :committed_undelivered
        ] do
      guard = self()
      tag = make_ref()

      {pid, ref} =
        spawn_monitor(fn ->
          if phase != :setup do
            send(guard, {tag, :ready, []})

            receive do
              {^tag, :start} ->
                if phase == :ready_only, do: exit(:normal)
                send(guard, {tag, :submitting})
                if phase == :confirmed, do: send(guard, {tag, :confirmed, self()})
                Process.sleep(:infinity)
            end
          end
        end)

      assert Ternlo.LiveHandoff.await_shutdown(
               pid,
               ref,
               tag,
               System.monotonic_time(:millisecond) + 300
             ) == expected

      refute Process.alive?(pid)
    end
  end

  test "queued completion at the watchdog deadline cannot succeed" do
    tag = make_ref()
    {owner, ref} = spawn_monitor(fn -> :ok end)
    send(self(), {tag, :finished, :live_verified})

    assert Ternlo.LiveHandoff.await_shutdown(owner, ref, tag, System.monotonic_time(:millisecond)) !=
             :live_verified
  end

  test "revocation during provider work fences renewal and consumes the operation" do
    {:ok, b} = B.open()
    {:ok, evidence} = B.collect(b, issue(b, true))
    {:links, [provider]} = Process.info(b, :links)
    :ok = :sys.suspend(provider)

    t =
      Task.async(fn ->
        receive do
          {:run, g} ->
            {B.invoke(b, g, :verify), B.receipt(b, g), B.invoke(b, g, :verify)}
        end
      end)

    {:ok, g} = B.grant(b, t.pid, :verify, evidence, until())
    send(t.pid, {:run, g})
    wait_pending(b, 100)
    assert :ok = B.revoke(b)
    :ok = :sys.resume(provider)
    assert {:denied, :uncommitted, :denied} = Task.await(t)
    assert %{active: false, writes: 3, pending: false, drains: 2} = B.stats(b)
    assert :ok = B.finish(b)
  end

  defp wait_pending(_, 0), do: flunk("no pending verification")

  defp wait_pending(b, n) do
    unless B.stats(b).pending do
      Process.sleep(2)
      wait_pending(b, n - 1)
    end
  end
end
