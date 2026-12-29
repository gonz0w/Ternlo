Code.require_file("../ops/hosts/otp_broker.exs", __DIR__)

defmodule Ternlo.OTPBrokerTest do
  use ExUnit.Case
  alias Ternlo.OTPBroker, as: B

  # A third process watches the pair even when the owner exits or the driver fails.
  defp watch(b, p) do
    parent = self()

    spawn_monitor(fn ->
      left = Map.new([b, p], fn pid -> {Process.monitor(pid), pid} end)
      send(parent, :watching)
      guard(left, System.monotonic_time(:millisecond) + 5000)
    end)
    |> tap(fn _ -> assert_receive :watching, 1000 end)
  end

  defp guard(left, _) when map_size(left) == 0, do: :ok

  defp guard(left, until) do
    receive do
      {:DOWN, m, :process, _, _} -> guard(Map.delete(left, m), until)
    after
      max(0, until - System.monotonic_time(:millisecond)) ->
        for pid <- Map.values(left), do: Process.exit(pid, :kill)
        exit(:shutdown_unconfirmed)
    end
  end

  defp stopped({pid, m}) do
    assert_receive {:DOWN, ^m, :process, ^pid, :normal}, 5200
  end

  defp pair do
    {:ok, b} = B.open()
    {:links, [p]} = Process.info(b, :links)
    {b, p, watch(b, p)}
  end

  defp close(b, guard) do
    :ok = B.close(b)
    stopped(guard)
  end

  defp grant(b, action, caller \\ self(), ms \\ 2000) do
    {:ok, r} = B.grant(b, caller, action, ms)
    r
  end

  defp commit(b, action) do
    r = grant(b, action)
    :pending = B.prepare(b, r, :a, action)
    assert_receive {:outcome, ^r, :committed}, 1500
    assert_receive :drained, 1500
    r
  end

  defp deliver(b, action) do
    r = commit(b, action)
    :delivered = B.release(b, r)
    r
  end

  test "real OTP mode requires handoff, consumes proofs and preserves receipts" do
    {b, _, g} = pair()
    id = commit(b, :issue)
    :denied = B.prepare(b, grant(b, :verify), :a, :verify)
    :delivered = B.release(b, id)
    :denied = B.release(b, id)
    :committed = B.receipt(b, id)
    commit(b, :verify)
    proof = commit(b, :proof)
    :denied = B.prepare(b, grant(b, :verify_proof), :a, :verify_proof)
    :delivered = B.release(b, proof)
    commit(b, :verify_proof)
    :denied = B.prepare(b, grant(b, :verify_proof), :a, :verify_proof)
    old = grant(b, :verify)
    deliver(b, :rotate)
    :denied = B.prepare(b, old, :a, :verify)
    commit(b, :verify)
    commit(b, :logout)
    assert %{writes: 7, releases: 3, slots: 0, active: false} = B.stats(b)
    close(b, g)
  end

  test "cancelled rotation keeps its commit but neither generation can present" do
    {b, p, g} = pair()
    deliver(b, :issue)
    old = grant(b, :verify)
    r = commit(b, :rotate)
    :ok = :sys.suspend(p)

    fresh =
      try do
        :ok = B.fence(b, r, :cancel)
        :committed = B.receipt(b, r)
        :denied = B.release(b, r)
        :denied = B.prepare(b, old, :a, :verify)
        ref = grant(b, :verify)
        :busy = B.prepare(b, ref, :a, :verify)
        ref
      after
        :ok = :sys.resume(p)
      end

    assert_receive :drained, 1000
    :denied = B.prepare(b, fresh, :a, :verify)
    assert %{writes: 2, releases: 1, slots: 0} = B.stats(b)
    close(b, g)
  end

  test "real timers retire an unused grant without any follow-up request" do
    {b, _, g} = pair()
    r = grant(b, :issue, self(), 40)
    assert_receive {:outcome, ^r, :expired}, 1500
    :denied = B.prepare(b, r, :a, :issue)
    assert %{writes: 0, slots: 0} = B.stats(b)
    close(b, g)
  end

  test "caller and store binding precede dispatch and cannot be passed to another caller" do
    {b, _, g} = pair()
    r = grant(b, :issue)
    :denied = B.prepare(b, r, :b, :issue)
    :denied = B.prepare(b, r, :a, :proof)
    :denied = Task.await(Task.async(fn -> B.prepare(b, r, :a, :issue) end))
    :denied = GenServer.call(b, {:advance, 42})
    :denied = GenServer.call(b, {:finish, r, :ok})
    assert %{reads: 0, writes: 0} = B.stats(b)
    deliver(b, :issue)

    t =
      Task.async(fn ->
        receive do
          {:use, op} -> B.prepare(b, op, :a, :verify)
        end
      end)

    send(t.pid, {:use, grant(b, :verify, t.pid)})
    :denied = Task.await(t)
    close(b, g)
  end

  for reason <- [:cancel, :revoke] do
    test "held OTP work is fenced by #{reason} until its private drain completes" do
      {b, p, g} = pair()
      :ok = :sys.suspend(p)
      r = grant(b, :issue)
      :pending = B.prepare(b, r, :a, :issue)
      :ok = B.fence(b, r, unquote(reason))
      n = grant(b, :issue)
      :busy = B.prepare(b, n, :a, :issue)
      :ok = :sys.resume(p)
      assert_receive :drained, 1500
      assert %{slots: 0, writes: 0, pending: false} = B.stats(b)
      :pending = B.prepare(b, n, :a, :issue)
      assert_receive {:outcome, ^n, :committed}, 1500
      :uncommitted = B.receipt(b, r)
      :denied = B.release(b, r)
      close(b, g)
    end
  end

  test "a missing drain acknowledgement closes the domain" do
    {b, p, g} = pair()
    :ok = :sys.suspend(p)
    r = grant(b, :issue)
    :pending = B.prepare(b, r, :a, :issue)
    :ok = B.fence(b, r, :cancel)
    assert_receive :domain_lost, 2000
    :unavailable = B.grant(b, self(), :issue, 100)
    :uncommitted = B.receipt(b, r)
    close(b, g)
  end

  test "provider loss after commit prohibits handoff" do
    {b, p, g} = pair()
    r = commit(b, :issue)
    Process.exit(p, :kill)
    assert_receive :domain_lost, 1000
    :committed = B.receipt(b, r)
    :denied = B.release(b, r)
    close(b, g)
  end

  for phase <- [:pending, :committed] do
    test "caller exits while #{phase}" do
      {b, p, g} = pair()
      parent = self()
      if unquote(phase) == :pending, do: :sys.suspend(p)

      {pid, m} =
        spawn_monitor(fn ->
          receive do
            {:use, r} ->
              :pending = B.prepare(b, r, :a, :issue)

              if unquote(phase) == :committed do
                receive do
                  {:outcome, ^r, :committed} -> :ok
                end
              end

              send(parent, :leaving)

              receive do
                :leave -> :ok
              end
          end
        end)

      send(pid, {:use, grant(b, :issue, pid)})
      assert_receive :leaving, 1500
      if unquote(phase) == :committed, do: assert_receive(:drained, 1000)
      send(pid, :leave)
      assert_receive {:DOWN, ^m, :process, ^pid, :normal}, 1000

      if unquote(phase) == :pending do
        %{pending: false} = B.stats(b)
        :sys.resume(p)
      end

      assert_receive :drained, 1500
      expected = if unquote(phase) == :pending, do: 0, else: 1
      assert %{writes: ^expected, releases: 0, slots: 0} = B.stats(b)
      close(b, g)
    end
  end

  test "ordinary messages cannot act as broker calls" do
    {b, _, g} = pair()
    r = commit(b, :issue)
    send(b, {:call, self(), {:release, r}})
    assert %{releases: 0} = B.stats(b)
    :delivered = B.release(b, r)
    close(b, g)
  end

  test "provider material stays out of status and failure logs" do
    log =
      ExUnit.CaptureLog.capture_log(fn ->
        {b, p, g} = pair()
        r = deliver(b, :issue)
        commit(b, :verify)

        for target <- [b, p] do
          status = inspect(:sys.get_status(target), limit: :infinity)
          false = String.contains?(status, [inspect(r), "recipient:", "records:", "seen:"])
        end

        GenServer.stop(p, :synthetic_failure)
        assert_receive :domain_lost, 1000
        close(b, g)
      end)

    false = String.contains?(log, ["recipient:", "records:", "seen:", "#Reference<"])
  end

  test "pending expiry causes cleanup even if no caller polls" do
    {b, p, g} = pair()
    :sys.suspend(p)
    r = grant(b, :issue, self(), 200)
    :pending = B.prepare(b, r, :a, :issue)
    assert_receive {:outcome, ^r, :expired}, 1000
    :sys.resume(p)
    assert_receive :drained, 1000
    assert %{writes: 0, slots: 0} = B.stats(b)
    close(b, g)
  end

  test "a delivered session expires and its slots drain without traffic" do
    {b, _, g} = pair()
    deliver(b, :issue)
    send(b, {:timeout, make_ref(), :wake})
    assert_receive :drained, 3200
    assert %{active: false, slots: 0, releases: 1} = B.stats(b)
    close(b, g)
  end

  test "provider loss returns one sanitized terminal result to the waiting caller" do
    {b, p, g} = pair()
    :ok = :sys.suspend(p)
    r = grant(b, :issue)
    :pending = B.prepare(b, r, :a, :issue)
    Process.exit(p, :kill)
    assert_receive {:outcome, ^r, :unavailable}, 1000
    assert_receive :domain_lost, 1000
    :uncommitted = B.receipt(b, r)
    assert %{pending: false, writes: 0, releases: 0} = B.stats(b)
    close(b, g)
  end

  test "a failed delegated release cannot be redirected by the owner" do
    {b, _, g} = pair()
    parent = self()

    worker =
      Task.async(fn ->
        receive do
          {:use, r} ->
            :pending = B.prepare(b, r, :a, :issue)

            receive do
              {:outcome, ^r, :committed} -> send(parent, :ready)
            end

            receive do
              :check -> {B.release(b, r), B.receipt(b, r)}
            end
        end
      end)

    r = grant(b, :issue, worker.pid)
    send(worker.pid, {:use, r})
    assert_receive :ready, 1000
    :denied = B.release(b, r)
    :ok = B.fence(b, r, :revoke)
    send(worker.pid, :check)
    {:denied, :committed} = Task.await(worker)
    assert %{writes: 1, releases: 0} = B.stats(b)
    close(b, g)
  end

  for who <- [:broker, :owner] do
    test "independent watchdog observes shutdown on #{who} loss during blocked work" do
      parent = self()

      owner =
        spawn(fn ->
          {:ok, b} = B.open()
          {:links, [p]} = Process.info(b, :links)
          :sys.suspend(p)
          :pending = B.prepare(b, grant(b, :issue), :a, :issue)
          send(parent, {:pair, b, p})

          receive do
            :stop -> :ok
          after
            4000 -> :ok
          end
        end)

      assert_receive {:pair, b, p}, 1000
      g = watch(b, p)
      if unquote(who) == :broker, do: Process.exit(b, :kill), else: send(owner, :stop)
      stopped(g)
      send(owner, :stop)
    end
  end
end

# A separate fixture exercises the decision logic with virtual instants.
# No provider, broker entry point or live grant is used in these tests.
defmodule Ternlo.OTPModelTest do
  use ExUnit.Case
  alias Ternlo.{OTPDomain, OTPVault}

  defp step(s, event, now \\ -50), do: OTPDomain.step(s, now, event)

  defp pending do
    key = make_ref()
    s = OTPDomain.new(self(), self(), key, -50)
    {{:ok, r}, s} = step(s, {:call, self(), {:grant, self(), :issue, 50}})
    {:pending, s} = step(s, {:call, self(), {:prepare, r, :a, :issue}})
    assert_receive {:work, ^key, job, :issue, nil}
    {s, key, r, job}
  end

  test "queued success, duplicate and stale drain cannot authorize later work" do
    {s, k, r, j} = pending()
    {:ok, s} = step(s, {:call, self(), {:fence, r, :cancel}})
    assert_receive {:prune, ^k, d, ^j, []}
    true = d != j
    {_, s} = step(s, {:done, k, j, :issue, :staged})
    assert s.writes == 0
    {_, s} = step(s, {:drained, k, d, j, 0})
    {{:ok, next}, s} = step(s, {:call, self(), {:grant, self(), :issue, 50}})
    {:pending, s} = step(s, {:call, self(), {:prepare, next, :a, :issue}})
    assert_receive {:work, ^k, j2, :issue, nil}
    {_, s} = step(s, {:done, k, j, :issue, :staged})
    {_, s} = step(s, {:done, k, j2, :proof, :staged})
    {_, s} = step(s, {:done, make_ref(), j2, :issue, :staged})
    assert s.writes == 0
    {_, s} = step(s, {:done, k, j2, :issue, :staged})
    {_, s} = step(s, {:done, k, j2, :issue, :staged})
    {_, s} = step(s, {:drained, k, d, j, 0})
    assert s.writes == 1 and s.drain != nil
    {_, s} = step(s, :tick, 950)
    refute s.available
  end

  test "a new admission at expiry cannot reuse an undrained provider" do
    {s, _, _, _} = pending()
    {{:ok, n}, s} = step(s, {:call, self(), {:grant, self(), :issue, 500}})
    {:busy, s} = step(s, {:call, self(), {:prepare, n, :a, :issue}}, 0)
    assert s.pending == nil and s.drain != nil
  end

  test "negative origin, equality at commit and rollback" do
    {s, k, _, j} = pending()
    {_, s} = step(s, {:done, k, j, :issue, :staged}, 0)
    assert s.writes == 0
    {_, s} = step(s, :tick, -1)
    refute s.available
  end

  test "renewal is capped and stale timer references cannot alter the schedule" do
    assert OTPDomain.renew(-1, 10) == 10
    assert OTPDomain.renew(-5000, 10) < 10
    {s, _, _, _} = pending()
    {_, s} = step(s, {:timeout, make_ref(), :wake})
    assert OTPDomain.deadline(s) == 0
  end

  test "failures spend the request without returning payloads" do
    for cause <- [:collision, :unavailable, :rejected] do
      {s, k, r, j} = pending()
      {_, s} = step(s, {:done, k, j, :issue, cause})
      assert_receive {:outcome, ^r, ^cause}
      assert s.writes == 0 and s.releases == 0
    end
  end

  test "deadline equality at handoff preserves the receipt and drops the slot" do
    {s, k, r, j} = pending()
    {_, s} = step(s, {:done, k, j, :issue, :staged})
    assert_receive {:prune, ^k, d, ^j, [^j]}
    {_, s} = step(s, {:drained, k, d, j, 1})
    {:denied, s} = step(s, {:call, self(), {:release, r}}, 0)
    {:committed, s} = step(s, {:call, self(), {:receipt, r}}, 0)
    assert s.session == nil and s.releases == 0 and s.writes == 1
    assert_received {:outcome, ^r, :committed}
    refute_received {:outcome, ^r, _}
  end

  test "session expiry finishes a waiting verification even before its own deadline" do
    {s, k, r, j} = pending()
    {_, s} = step(s, {:done, k, j, :issue, :staged})
    assert_receive {:prune, ^k, d, ^j, [^j]}
    {_, s} = step(s, {:drained, k, d, j, 1})
    {:delivered, s} = step(s, {:call, self(), {:release, r}})
    {{:ok, v}, s} = step(s, {:call, self(), {:grant, self(), :verify, 2000}}, 0)
    {:pending, s} = step(s, {:call, self(), {:prepare, v, :a, :verify}}, 0)
    {_, s} = step(s, :tick, 1950)
    assert_received {:outcome, ^v, :expired}
    assert s.writes == 1 and s.session == nil and s.pending == nil
  end

  test "status callbacks remove private markers from state, message and reason" do
    canary = "private-fixture-canary"

    for mod <- [Ternlo.OTPBroker, Ternlo.OTPProvider] do
      status = mod.format_status(%{state: canary, message: canary, reason: canary})
      false = String.contains?(inspect(status), canary)
    end
  end

  test "low entropy and unexpected errors cannot retain an operand or retry" do
    for cause <- [:low_entropy, {:error, "private-fixture-canary"}] do
      v = OTPVault.empty()

      {:unavailable, ^v} =
        OTPVault.protect(v, fn ->
          send(self(), :invoked)
          :erlang.error(cause)
        end)

      assert_received :invoked
      refute_received :invoked
    end
  end

  test "private fixture checks collision, malformed inputs and independent mismatch" do
    initial = OTPVault.empty()
    first = make_ref()
    {:staged, v} = OTPVault.stage(initial, first, :issue, <<1::256>>)
    {:collision, _} = OTPVault.stage(v, make_ref(), :proof, <<1::256>>)
    {:unavailable, _} = OTPVault.stage(v, make_ref(), :issue, <<2>>)
    :verified = OTPVault.compare(v, first, :session, <<1::256>>)
    :rejected = OTPVault.compare(v, first, :session, <<2::256>>)
    :rejected = OTPVault.compare(v, first, :session, <<2>>)
    :rejected = OTPVault.compare(v, first, :proof, <<1::256>>)
    empty = OTPVault.prune(v, [])
    {:collision, _} = OTPVault.stage(empty, make_ref(), :rotate, <<1::256>>)
    :unavailable = OTPVault.compare(empty, first, :session, <<1::256>>)
  end
end
