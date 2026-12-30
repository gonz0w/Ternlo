Code.require_file("otp_broker.exs", __DIR__)

defmodule Ternlo.CheckedOTP do
  @moduledoc "One approved, synthetic verification per disposable VM."
  alias Ternlo.OTPBroker, as: B

  defp now, do: System.monotonic_time(:millisecond)
  defp remaining(until), do: max(0, until - now())

  # Called synchronously through the pinned Erlang adapter. Only the argument
  # crosses the checked boundary. Consume the local slot before dispatch.
  def verify(g) do
    case Process.delete(:otp_verify_slot) do
      {^g, b, r, until} when is_reference(g) ->
        if now() < until do
          outcome =
            case B.prepare(b, r, :a, :verify) do
              :pending -> await_outcome(r, until)
              other -> other
            end

          Process.put(:otp_observation, {g, r, outcome})
          result(outcome)
        else
          Process.put(:otp_observation, {g, r, :expired})
          result(:expired)
        end

      _ ->
        Process.put(:otp_observation, :invalid)
        {:error, :Rejected}
    end
  end

  defp await_outcome(r, until) do
    receive do
      {:outcome, ^r, outcome} -> outcome
    after
      remaining(until) -> :timeout
    end
  end

  defp result(:committed), do: {:ok, :unit}

  defp result(reason) when reason in [:expired, :cancelled, :rejected, :denied],
    do: {:error, :Rejected}

  defp result(:busy), do: {:error, :Unavailable}
  defp result(_), do: {:error, :UnknownOutcome}

  # A receipt answers whether a write happened, not whether it was delivered.
  def decision(:committed, :committed, {:ok, :unit}, at, until) when at < until, do: :verified
  def decision(_, :committed, _, _, _), do: :committed_undelivered

  def decision(reason, :uncommitted, {:error, :Rejected}, _, _)
      when reason in [:expired, :cancelled, :rejected, :denied], do: :denied

  def decision(_, :uncommitted, _, _, _), do: :unavailable
  def decision(_, _, _, _, _), do: :unknown

  def finish(result, true), do: result
  def finish(:verified, false), do: :committed_undelivered
  def finish(:denied, false), do: :unavailable
  def finish(result, false), do: result

  # This process stays outside all broker calls. Install all monitors before
  # allowing issuance. No successful result leaves until all four have exited.
  def run(scenario) when scenario in [:renew, :revoke] do
    guard = self()
    tag = make_ref()
    deadline = now() + 5000
    {owner, m} = spawn_monitor(fn -> owner(guard, tag, scenario) end)
    await_shutdown(owner, m, tag, deadline)
  end

  def await_shutdown(owner, m, tag, deadline) do
    receive do
      {^tag, :ready, b, p, runner} ->
        monitors = Map.new([b, p, runner], fn pid -> {Process.monitor(pid), pid} end)

        send(owner, {tag, :start})
        watch(tag, Map.put(monitors, m, owner), deadline, :unknown, true)

      {:DOWN, ^m, :process, ^owner, _} ->
        :unavailable
    after
      remaining(deadline) ->
        terminate(%{m => owner})
        :unavailable
    end
  end

  defp watch(_, left, deadline, decision, clean) when map_size(left) == 0,
    do: finish(decision, clean and now() < deadline)

  defp watch(tag, left, deadline, decision, clean) do
    receive do
      {^tag, :decision, d} ->
        watch(tag, left, deadline, d, clean)

      {:DOWN, m, :process, pid, reason} when is_map_key(left, m) ->
        valid = left[m] == pid and reason == :normal
        watch(tag, Map.delete(left, m), deadline, decision, clean and valid)
    after
      remaining(deadline) ->
        terminate(left)
        finish(decision, false)
    end
  end

  # A final bounded wait lets the disposable VM observe forced teardown.
  # This path can never turn incomplete evidence into success.
  defp terminate(left) do
    until = now() + 1000
    for pid <- Map.values(left), do: Process.exit(pid, :kill)

    for {m, pid} <- left do
      receive do
        {:DOWN, ^m, :process, ^pid, _} -> :ok
      after
        remaining(until) -> Process.demonitor(m, [:flush])
      end
    end
  end

  defp owner(guard, tag, scenario) do
    {:ok, b} = B.open()
    {:links, [p]} = Process.info(b, :links)
    owner = self()
    runner = spawn_link(fn -> runner(owner, tag, b) end)
    send(guard, {tag, :ready, b, p, runner})

    receive do
      {^tag, :start} -> :ok
    end

    issue_until = now() + 2000
    {:ok, issue} = B.grant_until(b, runner, :issue, issue_until)
    send(runner, {tag, :issue, issue, issue_until})

    receive do
      {^tag, :delivered} -> :ok
    after
      remaining(issue_until) -> exit(:setup_failed)
    end

    true = now() < issue_until
    drain()
    settled(b, 1)

    until = now() + 2000
    {:ok, r} = B.grant_until(b, runner, :verify, until)
    if scenario == :revoke, do: :ok = B.fence(b, r, :revoke)
    true = now() < until
    send(runner, {tag, :verify, r, until})

    receive do
      {^tag, ^r, outcome, receipt, returned} ->
        d = decision(outcome, receipt, returned, now(), until)
        send(guard, {tag, :decision, d})

        case {scenario, d} do
          {:renew, :verified} ->
            drain()
            settled(b, 2)

          {:revoke, :denied} ->
            settled(b, 1)

          _ ->
            exit(:unexpected_outcome)
        end
    after
      remaining(until) ->
        B.fence(b, r, :revoke)
        # Bounded reconciliation only. Never grant a fresh operation window.
        receive do
          {^tag, ^r, outcome, receipt, returned} ->
            send(guard, {tag, :decision, decision(outcome, receipt, returned, now(), until)})
        after
          500 -> :ok
        end

        exit(:expired)
    end

    :ok = B.finish(b)

    receive do
      :domain_lost -> exit(:lost)
      :drained -> exit(:extra_drain)
    after
      0 -> :ok
    end
  catch
    _, _ -> exit(:failed)
  end

  defp drain do
    receive do
      :drained -> :ok
      :domain_lost -> exit(:lost)
    after
      1000 -> exit(:undrained)
    end
  end

  defp settled(b, n) do
    %{reads: ^n, writes: ^n, releases: 1, slots: 1, active: true, pending: false, draining: false} =
      B.stats(b)

    :ok
  end

  defp runner(owner, tag, b) do
    receive do
      {^tag, :issue, issue, until} ->
        true = now() < until
        :pending = B.prepare(b, issue, :a, :issue)
        :committed = await_outcome(issue, until)
        :committed = B.receipt(b, issue)
        :delivered = B.release(b, issue)
        send(owner, {tag, :delivered})
    end

    receive do
      {^tag, :verify, r, until} ->
        true = now() < until
        g = make_ref()
        Process.put(:otp_verify_slot, {g, b, r, until})
        returned = apply(:app, :run, [g])
        {^g, ^r, outcome} = Process.delete(:otp_observation)
        nil = Process.delete(:otp_verify_slot)
        if outcome in [:timeout, :busy, :unavailable, :expired], do: B.fence(b, r, :cancel)
        receipt = B.receipt(b, r)
        send(owner, {tag, r, outcome, receipt, returned})
    end
  catch
    _, _ -> exit(:failed)
  end
end
