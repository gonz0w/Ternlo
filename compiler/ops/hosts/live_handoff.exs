Code.require_file("handoff_broker.exs", __DIR__)

defmodule Ternlo.LiveHandoff do
  @moduledoc false
  alias Ternlo.HandoffBroker, as: B
  defp now, do: System.monotonic_time(:millisecond)
  defp remaining(until), do: max(0, until - now())

  def issue(g), do: invoke(:issue, g)
  def verify(g), do: invoke(:verify, g)

  defp invoke(action, g) do
    case Process.delete(:live_slot) do
      {^action, ^g, b, op, until} when is_reference(g) ->
        outcome = if now() < until, do: B.invoke(b, op, action), else: :expired
        Process.put(:live_observation, {g, op, outcome})

        case outcome do
          :staged when action == :issue -> {:ok, :unit}
          :renewed when action == :verify -> {:ok, :unit}
          :denied -> {:error, :Rejected}
          :unknown -> {:error, :UnknownOutcome}
          _ -> {:error, :Unavailable}
        end

      _ ->
        {:error, :Rejected}
    end
  end

  def run(mode)
      when mode in ~w(valid missing unrelated transferred wrong_action revoked revoked_after) do
    tag = make_ref()
    guard = self()
    deadline = now() + 5000
    {owner, ref} = spawn_monitor(fn -> owner(guard, tag, mode) end)
    await_shutdown(owner, ref, tag, deadline)
  end

  def await_shutdown(owner, ref, tag, deadline) do
    watch(tag, owner, %{ref => owner}, deadline, :unavailable)
  end

  # The guard never waits in a provider or broker call. Start each runner
  # only after installing its monitor. An incomplete run cannot report success.
  defp watch(tag, owner, left, deadline, result) do
    cond do
      now() >= deadline -> stop(left, result)
      map_size(left) == 0 -> result
      true -> await_event(tag, owner, left, deadline, result)
    end
  end

  defp await_event(tag, owner, left, deadline, result) do
    receive do
      {^tag, :ready, children} ->
        left =
          Enum.reduce(children, left, fn pid, acc -> Map.put(acc, Process.monitor(pid), pid) end)

        send(owner, {tag, :start})
        watch(tag, owner, left, deadline, :unavailable)

      {^tag, :submitting} ->
        send(owner, {tag, :dispatch})
        watch(tag, owner, left, deadline, :unknown)

      {^tag, :confirmed, runner} ->
        send(runner, {tag, :recorded})
        watch(tag, owner, left, deadline, :committed_undelivered)

      {^tag, :finished, decision} ->
        watch(tag, owner, left, deadline, decision)

      {:DOWN, m, :process, pid, :normal} when is_map_key(left, m) ->
        ^pid = left[m]
        watch(tag, owner, Map.delete(left, m), deadline, result)

      {:DOWN, m, :process, _, _} when is_map_key(left, m) ->
        stop(Map.delete(left, m), result)
    after
      remaining(deadline) -> stop(left, result)
    end
  end

  defp stop(left, result) do
    until = now() + 1000
    for pid <- Map.values(left), do: Process.exit(pid, :kill)

    for {m, pid} <- left do
      receive do
        {:DOWN, ^m, :process, ^pid, _} -> :ok
      after
        remaining(until) -> Process.demonitor(m, [:flush])
      end
    end

    case result do
      :live_verified -> :committed_undelivered
      :live_denied -> :unavailable
      other -> other
    end
  end

  defp owner(guard, tag, mode) do
    {:ok, b} = B.open()
    {:links, [p]} = Process.info(b, :links)
    {a, old, issue, :issued} = request(guard, tag, b, [b, p], :issue, :recipient, "valid", nil)
    {:ok, presentation} = B.collect(b, issue)
    true = is_reference(presentation)
    %{drains: 1, writes: 2, deliveries: 1, pending: false, active: true} = B.stats(b)

    input =
      case mode do
        "missing" -> nil
        "unrelated" -> make_ref()
        _ -> presentation
      end

    {runner, _, _, result} = request(guard, tag, b, [], :verify, input, mode, old)
    true = runner != a and not Process.alive?(a) and not Process.alive?(runner)
    %{deliveries: 1, pending: false, writes: writes, drains: drains, active: active} = B.stats(b)

    decision =
      case {mode, result, writes, drains, active} do
        {"valid", :verified, 3, 2, true} -> :live_verified
        {"revoked", :denied, 3, 2, false} -> :live_denied
        {"revoked_after", :denied, 4, 3, false} -> :live_denied
        {m, :denied, 2, 1, true} when m in ~w(transferred wrong_action) -> :live_denied
        {m, :denied, 2, 2, true} when m in ~w(missing unrelated) -> :live_denied
      end

    :ok = B.finish(b)
    send(guard, {tag, :finished, decision})
  catch
    _, _ -> exit(:incomplete)
  end

  defp request(guard, tag, b, children, action, input, mode, previous) do
    until = now() + 2000
    owner = self()
    {pid, ref} = spawn_monitor(fn -> runner(owner, guard, tag, b, action, until) end)
    {:ok, op} = B.grant(b, pid, action, input, until)
    if mode == "revoked", do: :ok = B.revoke(b)
    g = make_ref()
    arg = if mode == "transferred", do: previous, else: g
    call = if mode == "wrong_action", do: :issue, else: action
    send(guard, {tag, :ready, [pid | children]})

    receive do
      {^tag, :start} ->
        true = now() < until
        send(guard, {tag, :submitting})
    after
      remaining(until) -> exit(:timeout)
    end

    receive do
      {^tag, :dispatch} -> send(pid, {tag, op, g, call, arg})
    after
      remaining(until) -> exit(:timeout)
    end

    result = await_result(tag, pid, b, mode, until)

    receive do
      {:DOWN, ^ref, :process, ^pid, :normal} ->
        true = now() < until
        {pid, g, op, result}
    after
      remaining(until) -> exit(:timeout)
    end
  end

  defp await_result(tag, pid, b, mode, until) do
    receive do
      {^tag, ^pid, :renewed} when mode != :deciding ->
        if mode == "revoked_after", do: :ok = B.revoke(b)
        send(pid, {tag, :decide})
        await_result(tag, pid, b, :deciding, until)

      {^tag, ^pid, :complete, result} ->
        result
    after
      remaining(until) -> exit(:timeout)
    end
  end

  defp runner(owner, guard, tag, b, action, until) do
    receive do
      {^tag, op, g, call, arg} ->
        Process.put(:live_slot, {action, g, b, op, until})
        returned = apply(:app, call, [arg])
        nil = Process.delete(:live_slot)
        observed = Process.delete(:live_observation)
        receipt = B.receipt(b, op)

        if receipt == :committed do
          send(guard, {tag, :confirmed, self()})

          receive do
            {^tag, :recorded} -> :ok
          after
            remaining(until) -> exit(:timeout)
          end
        end

        true = now() < until

        result =
          case {action, observed, receipt, returned} do
            {:issue, {^g, ^op, :staged}, :committed, {:ok, :unit}} ->
              :delivered = B.release(b, op)
              :issued

            {:verify, {^g, ^op, :renewed}, :committed, {:ok, :unit}} ->
              send(owner, {tag, self(), :renewed})

              receive do
                {^tag, :decide} -> B.decide(b, op)
              after
                remaining(until) -> exit(:timeout)
              end

            {:verify, {^g, ^op, :denied}, :uncommitted, {:error, :Rejected}} ->
              :denied

            {:verify, nil, :denied, {:error, :Rejected}} when arg != g or call != action ->
              :denied
          end

        send(owner, {tag, self(), :complete, result})
    after
      remaining(until) -> exit(:timeout)
    end
  catch
    _, _ -> exit(:incomplete)
  end
end
