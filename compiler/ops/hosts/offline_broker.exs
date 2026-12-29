defmodule Ternlo.OfflineBroker do
  @moduledoc """
  Disposable, single-store model for deterministic host experiments only.
  The launcher drives time and provider completions. No credentials, sockets,
  native providers or Ternlo grants. Each call is a synchronous test barrier.
  """
  use GenServer

  @actions [:issue, :proof, :verify, :verify_proof, :rotate, :logout]
  @capacity 32
  @idle 5
  @lifetime 12

  def open, do: GenServer.start(__MODULE__, self())
  def grant(b, caller, action, deadline), do: call(b, {:grant, caller, action, deadline})
  def prepare(b, ref, store, action), do: call(b, {:prepare, ref, store, action})
  def finish(b, ref, result), do: call(b, {:finish, ref, result})
  def release(b, ref), do: call(b, {:release, ref})
  def receipt(b, ref), do: call(b, {:receipt, ref})
  def fence(b, ref, reason), do: call(b, {:fence, ref, reason})
  def advance(b, request, session), do: call(b, {:advance, request, session})
  def stats(b), do: call(b, :stats)

  defp call(b, msg) do
    GenServer.call(b, msg)
  catch
    :exit, _ -> :unavailable
  end

  @impl true
  def init(owner) do
    {:ok,
     %{
       owner: owner,
       monitor: Process.monitor(owner),
       request: 10,
       now: 10,
       available: true,
       epoch: 0,
       session: nil,
       pending: nil,
       ops: %{},
       issued: MapSet.new(),
       reads: 0,
       writes: 0,
       releases: 0
     }}
  end

  @impl true
  def format_status(_status), do: %{state: :redacted}

  @impl true
  def handle_info({:DOWN, m, :process, _, _}, %{monitor: m} = s), do: {:stop, :normal, s}
  def handle_info({:DOWN, _, :process, _, _}, s), do: {:noreply, sweep(s)}
  def handle_info(_, s), do: {:noreply, s}

  @impl true
  def handle_call(msg, {pid, _}, s) do
    # A DOWN from another sender need not have arrived at this barrier.
    if Process.alive?(s.owner) do
      {reply, next} = step(msg, pid, sweep(s))
      {:reply, reply, next}
    else
      {:stop, :normal, :unavailable, s}
    end
  end

  defp step(:stats, owner, %{owner: owner} = s) do
    counts = %{
      reads: s.reads,
      writes: s.writes,
      releases: s.releases,
      pending: if(s.pending, do: 1, else: 0),
      candidates: Enum.count(s.ops, fn {_, op} -> op.phase == :ready end),
      session: s.session && Map.take(s.session, [:idle, :absolute])
    }

    {counts, s}
  end

  defp step({:advance, request, now}, owner, %{owner: owner} = s) do
    if s.available and is_integer(request) and request >= s.request and
         is_integer(now) and now >= s.now do
      {:ok, sweep(%{s | request: request, now: now})}
    else
      {:unavailable, sweep(%{s | available: false, session: nil})}
    end
  end

  # The broker's private table is the namespace. Per-call references are
  # never imported into another instance or recycled after a failed attempt.
  defp step({:grant, caller, action, deadline}, owner, %{owner: owner} = s)
       when is_pid(caller) and node(caller) == node() and action in @actions and
              is_integer(deadline) do
    cond do
      not s.available ->
        {:unavailable, s}

      deadline <= s.request ->
        {:expired, s}

      not Process.alive?(caller) ->
        {:denied, s}

      map_size(s.ops) >= @capacity ->
        {:exhausted, s}

      true ->
        r = make_ref()

        op = %{
          caller: caller,
          watch: Process.monitor(caller),
          action: action,
          deadline: deadline,
          epoch: s.epoch,
          proof: proof_binding(s, action),
          phase: :granted,
          committed: false
        }

        {{:ok, r}, put_in(s.ops[r], op)}
    end
  end

  defp step({:prepare, r, :a, action}, pid, s) do
    case s.ops[r] do
      %{caller: ^pid, action: ^action, phase: :granted} = op ->
        if s.pending do
          {:busy, s}
        else
          next = %{s | reads: s.reads + 1}

          if eligible?(action, s.session) do
            {:pending, %{put_in(next.ops[r], %{op | phase: :pending}) | pending: r}}
          else
            {:rejected, retire(next, r)}
          end
        end

      _ ->
        {:denied, s}
    end
  end

  # Only the launcher's scripted provider can complete this exact pending call.
  defp step({:finish, r, result}, owner, %{owner: owner, pending: r} = s) when is_reference(r) do
    op = s.ops[r]

    case provider(s, op.action, result) do
      {:ok, next} -> commit(next, r, op)
      {:error, reason} -> {reason, retire(s, r)}
    end
  end

  defp step({:fence, r, reason}, pid, s) do
    case s.ops[r] do
      %{caller: caller}
      when (pid == s.owner and reason == :revoke) or
             (pid == caller and reason == :cancel) ->
        {:ok, retire(s, r)}

      _ ->
        {:denied, s}
    end
  end

  defp step({:receipt, r}, pid, s) do
    case s.ops[r] do
      %{caller: ^pid, committed: true} -> {:committed, s}
      %{caller: ^pid, phase: :closed} -> {:uncommitted, s}
      _ -> {:denied, s}
    end
  end

  # The caller is also the designated synthetic sink. Count a handoff exactly
  # once, without returning provider data or accepting a destination argument.
  defp step({:release, r}, pid, s) do
    case s.ops[r] do
      %{caller: ^pid, phase: :ready} ->
        {:delivered, retire(%{s | releases: s.releases + 1}, r)}

      _ ->
        {:denied, s}
    end
  end

  defp step(_, _, s), do: {:denied, s}

  defp eligible?(:issue, session), do: is_nil(session)
  defp eligible?(_, nil), do: false
  defp eligible?(:verify_proof, session), do: not is_nil(session.proof)
  defp eligible?(_, _), do: true

  # Integer markers model a bounded scripted provider. Equality here is
  # exclusively for synthetic labels. No real credentials enter this model.
  defp provider(s, action, {:issued, n})
       when action in [:issue, :rotate, :proof] and n in 1..65535 do
    if MapSet.member?(s.issued, n) do
      {:error, :collision}
    else
      {:ok, change(%{s | issued: MapSet.put(s.issued, n)}, action, n)}
    end
  end

  defp provider(s, action, {:presented, n})
       when action in [:verify, :verify_proof] and n in 1..65535 do
    expected = if action == :verify, do: s.session.id, else: s.session.proof
    if n == expected, do: {:ok, change(s, action, nil)}, else: {:error, :rejected}
  end

  defp provider(s, :logout, :logout), do: {:ok, invalidate(s)}
  defp provider(_, _, :rejected), do: {:error, :rejected}
  defp provider(_, _, _), do: {:error, :unavailable}

  # Proof replacements invalidate earlier proofs without rotating the session.
  defp proof_binding(%{session: session}, action) when action in [:proof, :verify_proof],
    do: session && session.proof

  defp proof_binding(_, _), do: nil

  # No provider call or mailbox wait between the checks and the update.
  # Receipt, generation and store change share this one local transition.
  defp commit(next, r, op) do
    phase = if op.action in [:issue, :rotate, :proof], do: :ready, else: :closed

    receipt = %{
      op
      | committed: true,
        phase: phase,
        epoch: next.epoch,
        proof: proof_binding(next, op.action)
    }

    next = %{next | ops: Map.put(next.ops, r, receipt), pending: nil, writes: next.writes + 1}
    next = if phase == :closed, do: retire(next, r), else: next
    {:committed, sweep(next)}
  end

  defp change(s, :issue, marker) do
    session = %{idle: s.now + @idle, absolute: s.now + @lifetime, proof: nil, id: marker}
    %{s | epoch: s.epoch + 1, session: session}
  end

  defp change(s, :proof, marker), do: put_in(s.session.proof, marker)
  defp change(s, :verify_proof, _), do: put_in(s.session.proof, nil)
  defp change(s, :verify, _), do: renew(s)

  defp change(s, :rotate, marker) do
    next = renew(s)
    %{next | epoch: s.epoch + 1, session: %{next.session | proof: nil, id: marker}}
  end

  defp renew(s), do: put_in(s.session.idle, min(s.now + @idle, s.session.absolute))
  defp invalidate(s), do: %{s | epoch: s.epoch + 1, session: nil}

  defp sweep(s) do
    s = if s.session != nil and s.now >= s.session.idle, do: invalidate(s), else: s

    Enum.reduce(s.ops, s, fn {r, op}, acc ->
      cond do
        op.phase == :closed ->
          acc

        not s.available or op.epoch != s.epoch or s.request >= op.deadline or
          op.proof != proof_binding(s, op.action) or not Process.alive?(op.caller) ->
          retire(acc, r)

        true ->
          acc
      end
    end)
  end

  defp retire(s, r) do
    op = s.ops[r]
    if op[:watch], do: Process.demonitor(op.watch, [:flush])
    receipt = %{caller: op.caller, phase: :closed, committed: op.committed}
    next = put_in(s.ops[r], receipt)
    if s.pending == r, do: %{next | pending: nil}, else: next
  end
end
