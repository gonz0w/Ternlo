defmodule Ternlo.CrossRequest do
  @moduledoc false
  # Private trace model. The test driver supplies trusted identities, clock samples
  # and outcomes. References are synthetic markers, never provider material.
  def new(owner) do
    %{
      owner: owner,
      now: 0,
      closed: false,
      ops: %{},
      pending: nil,
      handoff: nil,
      binding: nil,
      row: nil,
      recipient: nil,
      writes: 0,
      deliveries: 0
    }
  end

  def step(%{closed: true} = s, _, _), do: {:unavailable, s}

  def step(s, now, _) when not is_integer(now) or now < s.now or now >= 10_000,
    do: {:unavailable, discard(s)}

  def step(s, now, event) do
    s = %{s | now: now}
    s = if s.row && now >= s.row.idle, do: invalidate(s), else: s

    s =
      Enum.reduce(s.ops, s, fn {g, op}, acc ->
        if op.phase != :exited and now >= op.until, do: retire(acc, g), else: acc
      end)

    dispatch(s, event)
  end

  defp discard(s),
    do: %{
      s
      | closed: true,
        ops: %{},
        pending: nil,
        handoff: nil,
        binding: nil,
        row: nil,
        recipient: nil
    }

  # Writes doubles as the conditional store version, including while absent.
  defp write(s, row), do: %{s | writes: s.writes + 1, row: row}
  defp invalidate(s), do: write(%{s | pending: nil, handoff: nil, binding: nil}, nil)

  defp retire(s, g) do
    s = if s.pending == g, do: %{s | pending: nil}, else: s
    s = if match?(%{state: :staged, issuer: ^g}, s.row), do: invalidate(s), else: s
    put_in(s.ops[g].phase, :closed)
  end

  defp issuer_running?(%{row: %{state: :active, issuer: g}} = s), do: s.ops[g].phase != :exited
  defp issuer_running?(_), do: false

  defp dispatch(s, :tick), do: {:ok, s}

  defp dispatch(s, {:grant, owner, caller, action, input, ttl})
       when owner == s.owner and caller != nil and caller != owner and action in [:issue, :verify] and
              ttl in 1..2000 and map_size(s.ops) < 32 and is_nil(s.handoff) do
    if issuer_running?(s) or Enum.any?(s.ops, fn {_, op} -> op.caller == caller end) or
         (action == :issue and input != :recipient) do
      {:denied, s}
    else
      g = make_ref()

      op = %{
        caller: caller,
        action: action,
        input: input,
        version: s.writes,
        until: s.now + ttl,
        phase: :fresh,
        committed: false,
        observed: false
      }

      {{:ok, g}, put_in(s.ops[g], op)}
    end
  end

  defp dispatch(s, {:exit, owner}) when s.owner == owner, do: {:ok, discard(s)}

  defp dispatch(s, {:exit, caller}) do
    case Enum.find(s.ops, fn {_, op} -> op.caller == caller end) do
      nil -> {:denied, s}
      {g, _} -> {:ok, put_in(retire(s, g).ops[g].phase, :exited)}
    end
  end

  defp dispatch(s, {:revoke, owner}) when owner == s.owner, do: {:ok, invalidate(s)}

  defp dispatch(s, {:reconcile, owner, g})
       when owner == s.owner and g == s.handoff and is_reference(g),
       do: {:ok, %{s | handoff: nil}}

  defp dispatch(s, {:release, caller, g, fault})
       when fault in [:unavailable, :unknown_before, :unknown_after],
       do: operate(s, caller, g, {:release, fault})

  defp dispatch(s, {:commit, caller, g, fault})
       when fault in [:unavailable, :no_entropy, :unknown_before, :unknown_after],
       do: operate(s, caller, g, {:fault, fault})

  defp dispatch(s, {event, caller, g}), do: operate(s, caller, g, event)
  defp dispatch(s, _), do: {:denied, s}

  defp operate(s, caller, g, event) do
    case s.ops[g] do
      %{caller: ^caller, phase: phase} = op when phase != :exited ->
        apply_event(s, g, op, event)

      _ ->
        {:denied, s}
    end
  end

  defp apply_event(s, g, op, :receipt) do
    cond do
      op.committed -> {:committed, put_in(s.ops[g].observed, true)}
      op.phase == :closed or op.version != s.writes -> {:uncommitted, s}
      true -> {:denied, s}
    end
  end

  defp apply_event(s, g, %{phase: :fresh} = op, :begin) do
    eligible =
      case op.action do
        :issue -> is_nil(s.row)
        :verify -> match?(%{state: :active}, s.row)
      end

    if eligible and op.version == s.writes and is_nil(s.pending) and is_nil(s.handoff) do
      {:pending, put_in(%{s | pending: g}.ops[g].phase, :pending)}
    else
      {:denied, retire(s, g)}
    end
  end

  defp apply_event(s, g, op, _) when op.version != s.writes, do: {:denied, retire(s, g)}

  defp apply_event(s, g, op, {:fault, fault}) when s.pending == g do
    fail_operation(s, g, fault, fn -> commit(s, g, op) end)
  end

  defp apply_event(s, g, %{phase: :staged, observed: true} = op, {:release, fault}) do
    fail_operation(s, g, fault, fn -> apply_event(s, g, op, :release) end)
  end

  defp apply_event(s, g, op, :commit) when s.pending == g, do: commit(s, g, op)

  # Release and decision events represent an exact checked success in the
  # synthetic trace. A receipt alone cannot trigger either transition.
  defp apply_event(s, g, %{phase: :staged, observed: true}, :release)
       when s.row.issuer == g and s.row.state == :staged do
    next = write(s, %{s.row | state: :active})
    next = %{next | recipient: s.binding.presentation, handoff: g, deliveries: s.deliveries + 1}
    {:delivered, put_in(next.ops[g], %{s.ops[g] | phase: :delivered, version: next.writes})}
  end

  defp apply_event(s, g, %{phase: :delivered}, :ack) when s.handoff == g,
    do: {:ok, retire(%{s | handoff: nil}, g)}

  defp apply_event(s, g, %{phase: :renewed, observed: true}, :decide),
    do: {:verified, retire(s, g)}

  defp apply_event(s, _, _, _), do: {:denied, s}

  # Only the test oracle sees counts on either side of an uncertain write.
  defp fail_operation(s, g, fault, perform) do
    case fault do
      :unknown_before ->
        {:unknown, discard(s)}

      :unknown_after ->
        {_, next} = perform.()
        {:unknown, discard(next)}

      _ ->
        {:unavailable, retire(s, g)}
    end
  end

  defp commit(s, g, %{action: :issue}) do
    row = %{
      issuer: g,
      generation: make_ref(),
      state: :staged,
      verifier: make_ref(),
      idle: s.now + 2000,
      absolute: s.now + 8000
    }

    binding = %{presentation: make_ref(), verifier: row.verifier}
    committed(%{s | binding: binding}, g, row, :staged)
  end

  defp commit(s, g, op) do
    if op.input == s.binding.presentation and s.binding.verifier == s.row.verifier do
      committed(s, g, %{s.row | idle: min(s.now + 2000, s.row.absolute)}, :renewed)
    else
      {:denied, retire(s, g)}
    end
  end

  defp committed(s, g, row, phase) do
    next = write(%{s | pending: nil}, row)
    op = %{s.ops[g] | committed: true, phase: phase, version: next.writes}
    {phase, put_in(next.ops[g], op)}
  end
end
