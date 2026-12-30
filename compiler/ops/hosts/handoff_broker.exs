Code.require_file("cross_request.exs", __DIR__)
Code.require_file("otp_provider.exs", __DIR__)

defmodule Ternlo.HandoffBroker do
  @moduledoc false
  use GenServer
  alias Ternlo.{CrossRequest, OTPProvider}

  def open, do: GenServer.start(__MODULE__, self())
  def grant(b, pid, action, input, until), do: call(b, {:grant, pid, action, input, until})
  def invoke(b, op, action), do: call(b, {:invoke, op, action})
  def receipt(b, op), do: call(b, {:receipt, op})
  def release(b, op), do: call(b, {:release, op})
  def decide(b, op), do: call(b, {:decide, op})
  def collect(b, op), do: call(b, {:collect, op})
  def revoke(b), do: call(b, :revoke)
  def stats(b), do: call(b, :stats)
  def finish(b), do: call(b, :finish)

  defp call(b, event) do
    GenServer.call(b, event, 2000)
  catch
    :exit, _ -> :unknown
  end

  defp now, do: System.monotonic_time(:millisecond)

  @impl true
  def init(owner) do
    key = make_ref()
    {:ok, p} = OTPProvider.start_link(key)

    {:ok,
     %{
       owner: owner,
       watch: Process.monitor(owner),
       provider: p,
       key: key,
       start: now(),
       model: CrossRequest.new(owner),
       work: nil,
       slots: nil,
       drains: 0
     }}
  end

  @impl true
  def format_status(_), do: %{state: :redacted}

  defp step(s, event), do: advance(s, now(), event)

  defp advance(s, at, event) do
    {result, model} = CrossRequest.step(s.model, at - s.start, event)
    next = %{s | model: model}
    # Invalidation outside a provider job also needs an acknowledged prune.
    # While work is pending its completion owns the drain.
    if s.work == nil and s.model.row != nil and model.row == nil do
      {result, drain(next, make_ref())}
    else
      {result, next}
    end
  end

  defp reply({result, s}), do: {:reply, result, s}

  @impl true
  def handle_call(event, {pid, _} = from, s) do
    if Process.alive?(s.owner) and Process.alive?(s.provider) and Process.alive?(pid) do
      dispatch(event, pid, from, s)
    else
      {:stop, :normal, :unknown, s}
    end
  end

  defp dispatch({:grant, pid, action, input, until}, owner, _, %{owner: owner, work: nil} = s)
       when is_pid(pid) and is_integer(until) and action in [:issue, :verify] do
    at = now()

    if node(pid) == node() and Process.alive?(pid) do
      event = {:grant, owner, pid, action, input, until - at}
      {result, next} = advance(s, at, event)
      if match?({:ok, _}, result), do: Process.monitor(pid)
      {:reply, result, next}
    else
      {:reply, :denied, s}
    end
  end

  defp dispatch({:invoke, op, action}, pid, from, %{work: nil} = s) do
    with %{caller: ^pid, action: ^action} <- s.model.ops[op],
         {:pending, next} <- step(s, {:begin, pid, op}) do
      job = make_ref()
      {kind, input, source} = prepare(next, op, action)
      send(s.provider, {:work, s.key, job, kind, input})
      {:noreply, %{next | work: {job, kind, from, op, source}}}
    else
      {_, next} when is_map(next) -> {:reply, :denied, next}
      _ -> {:reply, :denied, s}
    end
  end

  defp dispatch({event, op}, pid, _, s) when event in [:receipt, :release, :decide],
    do: reply(step(s, {event, pid, op}))

  # Only the owner can collect a confirmed installation after observing exit.
  defp dispatch({:collect, op}, owner, _, %{owner: owner} = s) do
    with %{caller: issuer} <- s.model.ops[op],
         false <- Process.alive?(issuer),
         {:ok, next} <- step(s, {:exit, issuer}),
         {:ok, done} <- step(next, {:reconcile, owner, op}) do
      {:reply, {:ok, done.model.recipient}, done}
    else
      {_, next} when is_map(next) -> {:reply, :denied, next}
      _ -> {:reply, :denied, s}
    end
  end

  defp dispatch(:revoke, owner, _, %{owner: owner} = s),
    do: reply(step(s, {:revoke, owner}))

  defp dispatch(:stats, owner, _, %{owner: owner} = s) do
    {_, s} = step(s, :tick)

    {:reply,
     %{
       writes: s.model.writes,
       deliveries: s.model.deliveries,
       drains: s.drains,
       pending: s.work != nil,
       active: match?(%{state: :active}, s.model.row)
     }, s}
  end

  defp dispatch(:finish, owner, _, %{owner: owner, work: nil} = s) do
    :ok = GenServer.stop(s.provider, :normal, 500)
    {:stop, :normal, :ok, s}
  end

  defp dispatch(_, _, _, s), do: {:reply, :denied, s}

  defp prepare(_, _, :issue) do
    source = make_ref()
    {:issue, {:handoff, source}, source}
  end

  defp prepare(s, op, :verify) do
    # Independent lookups. An absent presentation never selects the current row.
    expected = Map.fetch!(s.slots, s.model.row.verifier)
    source = Map.get(s.slots, s.model.ops[op].input)
    {:verify_handoff, {expected, source}, source}
  end

  @impl true
  def handle_info(
        {:done, key, job, kind, result},
        %{key: key, work: {job, kind, {pid, _} = from, op, source}} = s
      ) do
    {outcome, next} =
      cond do
        not Process.alive?(pid) or not Process.alive?(s.owner) or not Process.alive?(s.provider) ->
          {_, next} = step(s, {:exit, pid})
          {:unavailable, next}

        kind == :issue and result == :staged ->
          case step(s, {:commit, pid, op}) do
            {:staged, next} ->
              slots = %{next.model.row.verifier => job, next.model.binding.presentation => source}
              {:staged, %{next | slots: slots}}

            other ->
              other
          end

        kind == :verify_handoff and result == :verified ->
          step(s, {:commit, pid, op})

        true ->
          {_, next} = step(s, {:commit, pid, op, :unavailable})
          {if(result == :rejected, do: :denied, else: :unavailable), next}
      end

    next = drain(%{next | work: nil}, job)
    GenServer.reply(from, outcome)
    {:noreply, next}
  end

  def handle_info({:DOWN, ref, :process, _, _}, %{watch: ref} = s), do: {:stop, :normal, s}

  def handle_info({:DOWN, _, :process, pid, _}, s) do
    {_, next} = step(s, {:exit, pid})
    {:noreply, next}
  end

  def handle_info(_, s), do: {:noreply, s}

  defp drain(s, job) do
    live = if s.model.row, do: Map.values(s.slots), else: []
    count = if live == [], do: 0, else: 1
    key = s.key
    tag = make_ref()
    until = now() + 1000
    send(s.provider, {:prune, key, tag, job, live})

    receive do
      {:drained, ^key, ^tag, ^job, ^count} ->
        if now() >= until, do: exit(:drain_timeout)
        %{s | drains: s.drains + 1, slots: if(count == 0, do: nil, else: s.slots)}
    after
      max(until - now(), 0) -> exit(:drain_timeout)
    end
  end

  @impl true
  def terminate(_, s) do
    if Process.alive?(s.provider), do: Process.exit(s.provider, :kill)
    :ok
  end
end
