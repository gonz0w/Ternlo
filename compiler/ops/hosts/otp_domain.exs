defmodule Ternlo.OTPDomain do
  @moduledoc false
  # One writer owns this state. Only the separate model tests supply time.
  @actions [:issue, :rotate, :proof, :verify, :verify_proof, :logout]
  @idle 2000
  @lifetime 8000

  def new(owner, provider, key, now) do
    %{
      owner: owner,
      provider: provider,
      key: key,
      now: now,
      available: is_integer(now),
      ops: %{},
      pending: nil,
      drain: nil,
      session: nil,
      epoch: 0,
      slots: 0,
      reads: 0,
      writes: 0,
      releases: 0
    }
  end

  def deadline(%{available: false}), do: nil

  def deadline(s) do
    grants = for {_, op} <- s.ops, op.phase != :closed, do: op.until

    Enum.min(
      Enum.reject([s.drain && s.drain.until, s.session && s.session.idle | grants], &is_nil/1),
      fn -> nil end
    )
  end

  def renew(now, absolute), do: min(now + @idle, absolute)

  def step(s, now, event) do
    before = s

    state =
      cond do
        not s.available -> s
        not is_integer(now) or now < s.now -> lose(s)
        s.drain != nil and now >= s.drain.until -> lose(s)
        not Process.alive?(s.provider) -> lose(s)
        true -> sweep(%{s | now: now})
      end

    # Expiration may retire a pending request while processing a fresh call.
    # Fence it before dispatch so that call cannot reuse the same slot.
    state = reconcile(before, state)
    {reply, next} = dispatch(state, event)
    {reply, reconcile(state, next)}
  end

  defp dispatch(s, {:call, pid, {:receipt, r}}) do
    case s.ops[r] do
      %{caller: ^pid, committed: true} -> {:committed, s}
      %{caller: ^pid, phase: :closed} -> {:uncommitted, s}
      _ -> {:denied, s}
    end
  end

  defp dispatch(s, {:call, pid, :stats}) when s.owner == pid do
    {%{
       writes: s.writes,
       reads: s.reads,
       releases: s.releases,
       slots: s.slots,
       active: s.session != nil,
       pending: s.pending != nil,
       draining: s.drain != nil
     }, s}
  end

  defp dispatch(%{available: false} = s, {:call, _, {:grant, _, _, _}}), do: {:unavailable, s}
  defp dispatch(%{available: false} = s, _), do: {:denied, s}

  # The checked host budgets the entire handoff, including time in the mailbox.
  defp dispatch(s, {:call, pid, {:grant_until, caller, action, until}})
       when pid == s.owner and is_integer(until) do
    if until <= s.now do
      {:expired, s}
    else
      dispatch(s, {:call, pid, {:grant, caller, action, until - s.now}})
    end
  end

  defp dispatch(s, {:call, pid, {:grant, caller, action, ms}})
       when s.owner == pid and is_pid(caller) and node(caller) == node() and
              action in @actions and ms in 1..2000 do
    cond do
      map_size(s.ops) >= 32 ->
        {:exhausted, s}

      not Process.alive?(caller) ->
        {:denied, s}

      true ->
        r = make_ref()

        op = %{
          caller: caller,
          action: action,
          epoch: s.epoch,
          proof: proof(s, action),
          until: s.now + ms,
          watch: Process.monitor(caller),
          phase: :granted,
          committed: false
        }

        {{:ok, r}, put_in(s.ops[r], op)}
    end
  end

  defp dispatch(s, {:call, pid, {:prepare, r, :a, action}}) do
    case s.ops[r] do
      %{caller: ^pid, action: ^action, phase: :granted} = op ->
        cond do
          s.pending || s.drain ->
            {:busy, s}

          not eligible?(s.session, op) ->
            {:denied, retire(s, r)}

          true ->
            job = make_ref()
            send(s.provider, {:work, s.key, job, action, input(s.session, action)})
            next = put_in(s.ops[r].phase, :pending)
            {:pending, %{next | pending: %{r: r, job: job, action: action}, reads: s.reads + 1}}
        end

      _ ->
        {:denied, s}
    end
  end

  defp dispatch(s, {:call, pid, {:fence, r, reason}}) do
    case s.ops[r] do
      %{caller: who, phase: phase}
      when phase != :closed and
             ((pid == s.owner and reason == :revoke) or (pid == who and reason == :cancel)) ->
        if phase == :pending, do: send(who, {:outcome, r, :cancelled})
        {:ok, retire(s, r)}

      _ ->
        {:denied, s}
    end
  end

  defp dispatch(s, {:call, pid, {:release, r}}) do
    case s.ops[r] do
      %{caller: ^pid, phase: :ready, action: action} ->
        # Eligibility and one-use consumption change in the same transition.
        field = if action == :proof, do: :proof, else: :id
        session = Map.update!(s.session, field, fn slot -> %{slot | recipient: slot.expected} end)
        {:delivered, close(%{s | session: session, releases: s.releases + 1}, r)}

      _ ->
        {:denied, s}
    end
  end

  defp dispatch(%{key: k, pending: %{r: r, job: j, action: a}} = s, {:done, k, j, a, result}) do
    op = s.ops[r]

    {outcome, next} =
      case {a, result} do
        {action, :staged} when action in [:issue, :rotate, :proof] ->
          {:committed, commit(s, r, op, j)}

        {action, :verified} when action in [:verify, :verify_proof, :logout] ->
          {:committed, commit(s, r, op, j)}

        {_, error} when error in [:collision, :unavailable, :rejected] ->
          {error, retire(s, r)}

        _ ->
          {:unavailable, retire(s, r)}
      end

    send(op.caller, {:outcome, r, outcome})
    {:ok, next}
  end

  defp dispatch(%{key: k, drain: %{tag: d, job: j, count: n}} = s, {:drained, k, d, j, n}) do
    send(s.owner, :drained)
    {:ok, %{s | drain: nil, slots: n}}
  end

  defp dispatch(s, _), do: {:denied, s}

  defp eligible?(nil, op), do: op.action == :issue

  defp eligible?(session, op) do
    session.caller == op.caller and session.id.recipient != nil and op.action != :issue and
      (op.action != :verify_proof or (session.proof != nil and session.proof.recipient != nil))
  end

  defp input(session, :verify), do: {session.id.expected, session.id.recipient}
  defp input(session, :verify_proof), do: {session.proof.expected, session.proof.recipient}
  defp input(_, _), do: nil
  defp proof(%{session: %{proof: %{expected: ref}}}, a) when a in [:proof, :verify_proof], do: ref
  defp proof(_, _), do: nil

  defp commit(s, r, op, job) do
    slot = %{expected: job, recipient: nil}

    next =
      case op.action do
        :issue ->
          session = %{
            caller: op.caller,
            id: slot,
            proof: nil,
            idle: s.now + @idle,
            absolute: s.now + @lifetime
          }

          %{s | epoch: s.epoch + 1, session: session}

        :rotate ->
          session = %{s.session | id: slot, proof: nil, idle: renew(s.now, s.session.absolute)}
          %{s | epoch: s.epoch + 1, session: session}

        :proof ->
          put_in(s.session.proof, slot)

        :verify ->
          put_in(s.session.idle, renew(s.now, s.session.absolute))

        :verify_proof ->
          put_in(s.session.proof, nil)

        :logout ->
          invalidate(s)
      end

    next = %{next | pending: nil, writes: s.writes + 1}
    op = %{op | committed: true, phase: :ready, epoch: next.epoch, proof: proof(next, op.action)}
    next = put_in(next.ops[r], op)
    next = if op.action in [:issue, :rotate, :proof], do: next, else: close(next, r)
    sweep(next)
  end

  defp invalidate(s), do: %{s | epoch: s.epoch + 1, session: nil}

  defp sweep(s) do
    expired = s.session != nil and s.now >= s.session.idle
    s = if expired, do: invalidate(s), else: s

    Enum.reduce(s.ops, s, fn {r, op}, acc ->
      cond do
        op.phase == :closed ->
          acc

        op.epoch != acc.epoch or op.proof != proof(acc, op.action) ->
          if op.phase == :pending do
            reason = if expired, do: :expired, else: :cancelled
            send(op.caller, {:outcome, r, reason})
          end

          close(acc, r)

        acc.now >= op.until ->
          unless op.committed, do: send(op.caller, {:outcome, r, :expired})
          retire(acc, r)

        not Process.alive?(op.caller) ->
          retire(acc, r)

        true ->
          acc
      end
    end)
  end

  defp retire(s, r) do
    s =
      case s.ops[r] do
        %{phase: :ready, action: :proof} -> put_in(s.session.proof, nil)
        %{phase: :ready} -> invalidate(s)
        _ -> s
      end

    close(s, r)
  end

  defp close(s, r) do
    op = s.ops[r]
    Process.demonitor(op.watch, [:flush])
    s = if op.phase == :pending, do: %{s | pending: nil}, else: s
    put_in(s.ops[r], %{caller: op.caller, phase: :closed, committed: op.committed})
  end

  defp live(%{session: nil}), do: []
  defp live(%{session: %{id: id, proof: nil}}), do: [id.expected]
  defp live(%{session: %{id: id, proof: p}}), do: [id.expected, p.expected]

  # A completion may already be queued, or its value may still be staged.
  # The broker knows the job identity before it asks for any material.
  defp reconcile(_, %{available: false} = s), do: s

  defp reconcile(before, s) do
    # If a slot disappears during another preparation, conservatively
    # abandon the preparation before pruning its inputs or staged output.
    s =
      if s.pending != nil and live(before) != live(s) do
        r = s.pending.r
        send(s.ops[r].caller, {:outcome, r, :cancelled})
        close(s, r)
      else
        s
      end

    ended = before.pending != nil and s.pending == nil

    if ended or live(before) != live(s) do
      job = if ended, do: before.pending.job, else: make_ref()
      d = make_ref()
      slots = live(s)
      send(s.provider, {:prune, s.key, d, job, slots})
      until = if s.drain, do: s.drain.until, else: s.now + 1000
      %{s | drain: %{tag: d, job: job, count: length(slots), until: until}}
    else
      s
    end
  end

  defp lose(s) do
    next =
      Enum.reduce(s.ops, s, fn {r, op}, acc ->
        if op.phase == :pending, do: send(op.caller, {:outcome, r, :unavailable})
        if op.phase == :closed, do: acc, else: close(acc, r)
      end)

    %{next | available: false, session: nil, drain: nil, slots: 0}
  end
end
