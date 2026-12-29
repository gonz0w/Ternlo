Code.require_file("../ops/hosts/offline_broker.exs", __DIR__)

defmodule Ternlo.OfflineBrokerTest do
  use ExUnit.Case, async: true
  alias Ternlo.OfflineBroker, as: B

  setup do
    {:ok, b} = B.open()
    %{b: b}
  end

  defp grant(b, action, deadline \\ 50, caller \\ self()) do
    assert {:ok, ref} = B.grant(b, caller, action, deadline)
    ref
  end

  defp pending(b, action, deadline \\ 50) do
    ref = grant(b, action, deadline)
    assert :pending = B.prepare(b, ref, :a, action)
    ref
  end

  defp commit(b, action) do
    ref = pending(b, action)

    event =
      case action do
        :verify -> {:presented, 1}
        :verify_proof -> {:presented, 2}
        :logout -> :logout
        _ -> {:issued, B.stats(b).writes + 1}
      end

    assert :committed = B.finish(b, ref, event)
    ref
  end

  defp issue(b) do
    ref = commit(b, :issue)
    assert :delivered = B.release(b, ref)
    ref
  end

  test "authority precedes access and each grant admits one matching operation", %{b: b} do
    r = grant(b, :issue)
    assert :denied = B.prepare(b, make_ref(), :a, :issue)
    assert :denied = B.prepare(b, r, :b, :issue)
    assert :denied = B.prepare(b, r, :a, :proof)
    assert :denied = Task.async(fn -> B.prepare(b, r, :a, :issue) end) |> Task.await()
    assert :denied = Task.async(fn -> B.grant(b, self(), :issue, 20) end) |> Task.await()
    assert %{reads: 0, writes: 0, releases: 0} = B.stats(b)
    assert :pending = B.prepare(b, r, :a, :issue)
    assert :denied = B.prepare(b, r, :a, :issue)
    assert :denied = Task.async(fn -> B.finish(b, r, {:issued, 1}) end) |> Task.await()
    assert :committed = B.finish(b, r, {:issued, 1})
    assert :denied = B.prepare(b, r, :a, :issue)
  end

  test "lost acknowledgement permits receipt lookup only", %{b: b} do
    r = commit(b, :issue)
    assert %{writes: 1, releases: 0} = B.stats(b)
    assert :denied = Task.async(fn -> B.release(b, r) end) |> Task.await()
    assert :delivered = B.release(b, r)
    assert :committed = B.receipt(b, r)
    assert :denied = Task.async(fn -> B.receipt(b, r) end) |> Task.await()
    assert :denied = B.release(b, r)
    assert :denied = B.finish(b, r, {:issued, 1})
    assert %{writes: 1, releases: 1} = B.stats(b)
  end

  for signal <- [:revoke, :cancel] do
    test "#{signal} fences pending work before slot reuse", %{b: b} do
      r = pending(b, :issue)
      assert :busy = B.prepare(b, grant(b, :issue), :a, :issue)
      assert :ok = B.fence(b, r, unquote(signal))
      next = pending(b, :issue)
      assert :denied = B.finish(b, r, {:issued, 1})
      assert :denied = B.release(b, r)
      assert :uncommitted = B.receipt(b, r)
      assert %{writes: 0, releases: 0, pending: 1} = B.stats(b)
      assert :committed = B.finish(b, next, {:issued, 1})
    end

    test "#{signal} after commit suppresses delivery without undoing rotation", %{b: b} do
      issue(b)
      old = grant(b, :verify)
      r = commit(b, :rotate)
      assert :ok = B.fence(b, r, unquote(signal))
      assert :committed = B.receipt(b, r)
      assert :denied = B.release(b, r)
      assert :denied = B.prepare(b, old, :a, :verify)
      assert %{writes: 2, releases: 1, candidates: 0} = B.stats(b)
    end
  end

  test "logout and rotation invalidate outstanding proofs and handoffs", %{b: b} do
    issue(b)
    p = commit(b, :proof)
    assert :delivered = B.release(b, p)
    commit(b, :verify_proof)
    stale = grant(b, :verify_proof)
    r = commit(b, :rotate)
    assert :denied = B.prepare(b, stale, :a, :verify_proof)
    assert :rejected = B.prepare(b, grant(b, :verify_proof), :a, :verify_proof)
    commit(b, :logout)
    assert :denied = B.release(b, r)
    assert :committed = B.receipt(b, r)
    assert :rejected = B.prepare(b, grant(b, :verify), :a, :verify)
    assert %{session: nil, candidates: 0, releases: 2} = B.stats(b)
  end

  test "request deadline at admission, commit and delivery is exclusive", %{b: b} do
    assert :expired = B.grant(b, self(), :issue, 10)
    r = pending(b, :issue, 11)
    assert :ok = B.advance(b, 11, 10)
    assert :denied = B.finish(b, r, {:issued, 1})
    assert %{pending: 0, writes: 0} = B.stats(b)
    next = pending(b, :issue, 12)
    assert :committed = B.finish(b, next, {:issued, 1})
    assert :ok = B.advance(b, 12, 10)
    assert :denied = B.release(b, next)
    assert %{writes: 1, candidates: 0, releases: 0} = B.stats(b)
  end

  test "session equality expires even with request time remaining", %{b: b} do
    r = commit(b, :issue)
    assert :ok = B.advance(b, 10, 15)
    assert :denied = B.release(b, r)
    assert %{session: nil, candidates: 0} = B.stats(b)
    issue(b)
    v = pending(b, :verify)
    assert :ok = B.advance(b, 10, 20)
    assert :denied = B.finish(b, v, {:presented, 2})
    assert %{session: nil, pending: 0, writes: 2} = B.stats(b)
  end

  test "idle renewal and rotation preserve the original absolute limit", %{b: b} do
    issue(b)
    assert :ok = B.advance(b, 10, 14)
    v = commit(b, :verify)
    assert :denied = B.release(b, v)
    assert :denied = B.prepare(b, v, :a, :verify)
    assert %{session: %{idle: 19, absolute: 22}} = B.stats(b)
    assert :ok = B.advance(b, 10, 18)
    commit(b, :rotate)
    assert %{session: %{idle: 22, absolute: 22}} = B.stats(b)
    assert :ok = B.advance(b, 10, 22)
    assert %{session: nil, candidates: 0} = B.stats(b)
  end

  test "rollback or missing clock invalidates the whole disposable domain" do
    for {request, session} <- [{9, 10}, {10, 9}, {10, :unavailable}] do
      {:ok, b} = B.open()
      r = commit(b, :issue)
      assert :unavailable = B.advance(b, request, session)
      assert :denied = B.release(b, r)
      assert :unavailable = B.advance(b, 12, 12)
      assert :unavailable = B.grant(b, self(), :issue, 40)
      assert %{session: nil, candidates: 0, releases: 0} = B.stats(b)
      GenServer.stop(b)
    end
  end

  test "failed preparation never renews or releases and errors stay sanitized", %{b: b} do
    issue(b)
    B.advance(b, 10, 14)

    for {action, event, expected} <- [
          {:rotate, {:issued, 1}, :collision},
          {:rotate, :entropy_down, :unavailable},
          {:verify, :store_down, :unavailable},
          {:verify, :rejected, :rejected},
          {:verify, :provider_down, :unavailable},
          {:verify, {:error, "synthetic-marker"}, :unavailable}
        ] do
      r = pending(b, action)
      assert ^expected = B.finish(b, r, event)
      assert :denied = B.finish(b, r, {:issued, 1})
      assert :denied = B.release(b, r)
      assert :uncommitted = B.receipt(b, r)
      assert %{writes: 1, releases: 1, pending: 0, session: %{idle: 15}} = B.stats(b)
      refute inspect(:sys.get_status(b)) =~ "synthetic-marker"
    end
  end

  test "caller death retires pending work while owner remains", %{b: b} do
    parent = self()

    {pid, mon} =
      spawn_monitor(fn ->
        receive do
          {:grant, r} -> send(parent, B.prepare(b, r, :a, :issue))
        end
      end)

    r = grant(b, :issue, 50, pid)
    send(pid, {:grant, r})
    assert_receive :pending
    assert_receive {:DOWN, ^mon, :process, ^pid, :normal}
    assert :denied = B.finish(b, r, {:issued, 1})
    assert %{writes: 0, pending: 0} = B.stats(b)
    issue(b)
  end

  test "owner exit stops the domain and restart rejects all old references", %{b: fresh} do
    parent = self()

    owner =
      spawn(fn ->
        {:ok, b} = B.open()
        send(parent, {b, commit(b, :issue)})

        receive do
          :stop -> :ok
        end
      end)

    assert_receive {b, r}
    mon = Process.monitor(b)
    send(owner, :stop)
    assert_receive {:DOWN, ^mon, :process, ^b, :normal}
    assert :denied = B.release(fresh, r)
    assert :denied = B.finish(fresh, r, {:issued, 1})
    assert %{writes: 0, session: nil} = B.stats(fresh)
  end

  test "replacing or consuming a proof retires its handoff and earlier presentation", %{b: b} do
    issue(b)
    first = commit(b, :proof)
    stale = grant(b, :verify_proof)
    second = commit(b, :proof)
    assert :denied = B.release(b, first)
    assert :denied = B.prepare(b, stale, :a, :verify_proof)
    assert :committed = B.finish(b, pending(b, :verify_proof), {:presented, 3})
    assert :denied = B.release(b, second)
    assert %{candidates: 0, releases: 1} = B.stats(b)
  end

  test "a synthetic marker belongs to one purpose and cannot be reissued", %{b: b} do
    id = pending(b, :issue)
    assert :committed = B.finish(b, id, {:issued, 101})
    assert :delivered = B.release(b, id)
    assert :collision = B.finish(b, pending(b, :rotate), {:issued, 101})
    assert :committed = B.finish(b, pending(b, :proof), {:issued, 102})
    assert :rejected = B.finish(b, pending(b, :verify_proof), {:presented, 101})
    assert :rejected = B.finish(b, pending(b, :verify), {:presented, 102})
    assert :committed = B.finish(b, pending(b, :verify), {:presented, 101})
    assert :committed = B.finish(b, pending(b, :rotate), {:issued, 103})
    assert :rejected = B.finish(b, pending(b, :verify), {:presented, 101})
    assert :collision = B.finish(b, pending(b, :rotate), {:issued, 101})
    assert %{writes: 4, releases: 1} = B.stats(b)
    refute inspect(:sys.get_status(b)) =~ inspect(id)
    refute inspect(B.stats(b)) =~ "101"
  end

  test "exhaustion does not evict an uncertain receipt", %{b: b} do
    r = issue(b)
    for _ <- 2..32, do: grant(b, :verify)
    assert :exhausted = B.grant(b, self(), :verify, 50)
    assert :committed = B.receipt(b, r)
    assert :denied = B.release(b, r)
  end

  test "a closed receipt retains no extra caller monitor", %{b: b} do
    issue(b)
    baseline = Process.info(b, :monitors)
    r = commit(b, :verify)
    assert :committed = B.receipt(b, r)
    assert Process.info(b, :monitors) == baseline
  end

  test "only the delegated caller can accept the committed candidate", %{b: b} do
    parent = self()

    worker =
      Task.async(fn ->
        receive do
          {:grant, r} ->
            assert :denied = B.fence(b, r, :revoke)
            assert :denied = B.stats(b)
            send(parent, B.prepare(b, r, :a, :issue))

            receive do
              :accept ->
                # Ignore the reply, then reconcile through the original receipt.
                _ = B.release(b, r)
                {B.receipt(b, r), B.release(b, r)}
            end
        end
      end)

    r = grant(b, :issue, 50, worker.pid)
    send(worker.pid, {:grant, r})
    assert_receive :pending, 1000
    assert :committed = B.finish(b, r, {:issued, 7})
    assert :denied = B.release(b, r)
    send(worker.pid, :accept)
    assert {:committed, :denied} = Task.await(worker)
    assert %{writes: 1, releases: 1, candidates: 0} = B.stats(b)
  end
end
