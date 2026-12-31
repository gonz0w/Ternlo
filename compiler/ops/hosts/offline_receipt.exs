defmodule Ternlo.OfflineReceipt do
  @moduledoc """
  Offline authorization policy for a single synthetic record. Each store
  runs a whole step before returning the new state or answering its owner.
  The store supplies its own internal transition function, never the event.
  """
  @identity [:principal, :scope, :audience, :record, :recipient]
  @faults [:ok, :lost_before, :lost_after, :unavailable]

  def step(state, now, event, transition) do
    {ledger, store} = Map.pop(state, :authorization)
    {view, _} = transition.(store, :view)
    s = %{ledger: ledger, store: store, now: now, view: view, transition: transition}
    {reply, next} = dispatch(s, event)
    state = if next.ledger, do: Map.put(next.store, :authorization, next.ledger), else: next.store
    {reply, state}
  end

  defp dispatch(%{ledger: nil, view: %{status: :active}} = s, {:bind, identity})
       when is_map(identity) do
    if map_size(identity) == length(@identity) and
         Enum.all?(@identity, &is_reference(identity[&1])) do
      ledger = %{identity: identity, ops: %{}, history: %{}, effects: 0, gate: :open}
      {:bound, %{s | ledger: ledger}}
    else
      {:denied, s}
    end
  end

  defp dispatch(%{ledger: nil} = s, _), do: {:denied, s}

  defp dispatch(s, :stats) do
    status = if s.ledger.gate == :closed, do: :closed, else: s.view.status
    {Map.merge(s.view, %{status: status, effects: s.ledger.effects}), s}
  end

  defp dispatch(%{ledger: %{gate: :closed}} = s, _), do: {:closed, s}

  defp dispatch(s, {:time, t}) do
    case change(s, {:time, t}) do
      {:ok, next} -> {:ok, next}
      {_, next} -> {:unavailable, discard(next)}
    end
  end

  # Loss notifications still invalidate outstanding operations during quarantine.
  defp dispatch(s, {:down, who}) do
    ops =
      Map.new(s.ledger.ops, fn {id, op} ->
        if who in [op.binding.caller, op.binding.runner],
          do: {id, %{op | stage: :done}},
          else: {id, op}
      end)

    {:ok, put_in(s.ledger.ops, ops)}
  end

  defp dispatch(s, {:cancel, id}) do
    case s.ledger.ops[id] do
      nil -> {:denied, s}
      %{stage: :done} -> {:denied, s}
      _ -> finish(s, id, :cancelled)
    end
  end

  defp dispatch(s, {:lookup, domain, id, phase}), do: lookup(s, {domain, id, phase}, :ok)

  defp dispatch(s, {:lookup, domain, id, phase, :unavailable}),
    do: lookup(s, {domain, id, phase}, :unavailable)

  defp dispatch(%{ledger: %{gate: gate}} = s, _) when gate != :open, do: {:quarantined, s}

  defp dispatch(s, {:receipt, id, phase}), do: {s.ledger.history[{s.view.domain, id, phase}], s}
  defp dispatch(s, :revoke), do: admin(s, :revoke, s.view[:family])
  defp dispatch(s, {:rotate, marker}), do: admin(s, :rotate, marker)

  defp dispatch(s, {:grant, binding, marker}) when is_map(binding) do
    with %{caller: caller, runner: runner}
         when is_reference(caller) and is_reference(runner) and caller != runner <- binding,
         true <- Map.drop(binding, [:caller, :runner]) == s.ledger.identity,
         true <- s.view.status == :active,
         false <-
           Enum.any?(s.ledger.ops, fn {_, op} ->
             op.binding.runner in [runner, caller] or op.binding.caller in [runner, caller]
           end),
         {{:ok, id}, next} <- change(s, {:plan, :renew, marker}) do
      tag = make_ref()
      op = %{binding: binding, tag: tag, stage: :planned, deadline: s.now + 2000}
      {{:ok, id, tag}, put_in(next.ledger.ops[id], op)}
    else
      _ -> {:denied, s}
    end
  end

  defp dispatch(s, event) when is_tuple(event) and tuple_size(event) >= 2 do
    id = elem(event, 1)

    case s.ledger.ops[id] do
      nil -> {:denied, s}
      %{stage: :done} -> {:denied, s}
      op -> advance(s, id, op, event)
    end
  end

  defp dispatch(s, _), do: {:denied, s}

  defp change(s, event) do
    {reply, store} = s.transition.(s.store, event)
    {reply, %{s | store: store}}
  end

  defp admin(s, action, input) do
    case change(s, {:plan, action, input}) do
      {{:ok, id}, next} -> change(next, {:commit, id})
      other -> other
    end
  end

  defp advance(s, id, %{stage: :planned, binding: b} = op, {:renew, _, b, fault})
       when fault in @faults do
    submit(s, id, :renew, op, fault)
  end

  defp advance(s, id, %{stage: :renewed, binding: b} = op, {:returned, _, b, {:ok, :unit}})
       when s.now < op.deadline do
    observed = Map.merge(op, %{stage: :observed, drain_by: min(op.deadline, s.now + 1000)})
    {:observed, put_in(s.ledger.ops[id], observed)}
  end

  defp advance(s, id, %{stage: :observed, tag: tag} = op, {:drained, _, tag, :ok})
       when s.now < op.drain_by do
    if current?(s, id, op) do
      {:ready, put_in(s.ledger.ops[id].stage, :ready)}
    else
      finish(s, id, :denied)
    end
  end

  defp advance(s, id, %{stage: :ready, binding: b} = op, {:consume, _, b, fault})
       when fault in @faults do
    if current?(s, id, op), do: submit(s, id, :effect, op, fault), else: finish(s, id, :denied)
  end

  defp advance(s, id, _, _), do: finish(s, id, :denied)

  defp current?(s, id, op) do
    r = s.ledger.history[{s.view.domain, id, :renew}]
    v = s.view

    v.status == :active and r.result == :renewed and r.binding == op.binding and
      r.version == v.version and r.generation == v.generation and r.family == v.family and
      r.last_seen <= s.now and s.now < min(op.deadline, min(v.idle, v.absolute))
  end

  defp submit(s, id, phase, _, :lost_before), do: quarantine(s, id, phase)
  defp submit(s, id, _, _, :unavailable), do: finish(s, id, :unavailable)

  defp submit(s, id, phase, op, fault) do
    {result, next} =
      case phase do
        :renew -> change(s, {:commit, id})
        :effect -> {:applied, update_in(s.ledger.effects, &(&1 + 1))}
      end

    # Still inside this store transition. No read of a later owner snapshot.
    {view, _} = next.transition.(next.store, :view)

    receipt =
      Map.merge(Map.take(view, [:domain, :family, :generation, :version]), %{
        binding: op.binding,
        operation: id,
        phase: phase,
        result: result,
        last_seen: s.now
      })

    next = put_in(next.ledger.history[{view.domain, id, phase}], receipt)

    cond do
      fault == :lost_after -> quarantine(next, id, phase)
      result == :renewed -> {:renewed, put_in(next.ledger.ops[id].stage, :renewed)}
      true -> finish(next, id, result)
    end
  end

  defp finish(s, id, result), do: {result, put_in(s.ledger.ops[id].stage, :done)}

  defp quarantine(s, id, phase) do
    next = put_in(s.ledger.gate, {s.view.domain, id, phase})
    finish(next, id, :unknown)
  end

  defp lookup(%{ledger: %{gate: key}} = s, key, availability) do
    case {availability, s.ledger.history[key]} do
      {:ok, %{result: result}} -> {result, put_in(s.ledger.gate, :open)}
      _ -> {:unknown, discard(s)}
    end
  end

  defp lookup(s, _, _), do: {:denied, s}

  defp discard(s), do: %{s | ledger: %{s.ledger | gate: :closed, ops: %{}, history: %{}}}
end
