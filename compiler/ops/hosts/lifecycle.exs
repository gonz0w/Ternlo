Code.require_file("offline_receipt.exs", __DIR__)

defmodule Ternlo.ValueStore do
  @moduledoc false
  def new do
    %{
      owner: self(),
      domain: make_ref(),
      version: make_ref(),
      now: 0,
      row: nil,
      plans: %{},
      log: %{},
      writes: 0,
      installations: 0,
      gate: :open
    }
  end

  defp status(%{gate: :closed}), do: :closed
  defp status(%{row: nil}), do: :empty
  defp status(s), do: s.row.status

  def apply_event(s, _) when s.owner != self(), do: {:denied, s}

  def apply_event(s, {:authorization, {:bind, _}})
      when s.gate != :open or not is_map(s.row) or s.row.collected != true, do: {:denied, s}

  def apply_event(s, {:authorization, event}) do
    Ternlo.OfflineReceipt.step(s, s.now, event, &apply_event/2)
  end

  def apply_event(%{authorization: _} = s, _), do: {:denied, s}

  def apply_event(s, {:live, origin, until, runner, event}) do
    now = System.monotonic_time(:millisecond)

    case apply_event(s, {:time, now - origin}) do
      {:ok, next} ->
        if now < until and Process.alive?(runner),
          do: apply_event(next, event),
          else: {:denied, next}

      failure ->
        failure
    end
  end

  def apply_event(s, :view) do
    view =
      Map.take(s, [:domain, :version, :writes, :installations]) |> Map.put(:status, status(s))

    {Map.merge(view, Map.take(s.row || %{}, [:family, :generation, :idle, :absolute])), s}
  end

  def apply_event(%{gate: :closed} = s, _), do: {:closed, s}
  def apply_event(s, {:outcome, id, phase}), do: {s.log[{s.domain, id, phase}], s}

  def apply_event(%{gate: {id, phase}} = s, {:lookup, id, phase, :unavailable}),
    do: {:unknown, discard(s)}

  def apply_event(%{gate: {id, phase}} = s, {:lookup, id, phase}) do
    case s.log[{s.domain, id, phase}] do
      nil -> {:unknown, discard(s)}
      result -> {result, %{s | gate: :open}}
    end
  end

  def apply_event(s, {:lookup, _, _}), do: {:denied, s}

  def apply_event(s, {:time, n}) when is_integer(n) and n >= s.now and n < 10000 do
    s = %{s | now: n}

    if s.row &&
         (n >= s.row.idle or n >= s.row.absolute or
            (s.row.status == :pending and n >= s.row.until)) do
      {:ok, write(s, nil)}
    else
      {:ok, s}
    end
  end

  def apply_event(s, {:time, _}), do: {:unavailable, discard(s)}
  def apply_event(%{gate: gate} = s, _) when gate != :open, do: {:quarantined, s}

  def apply_event(s, {:plan, action, input})
      when action in [:issue, :rotate, :renew, :logout, :revoke] and map_size(s.plans) < 32 do
    id = make_ref()
    plan = %{version: s.version, action: action, input: input, until: s.now + 2000}
    {{:ok, id}, put_in(s.plans[id], plan)}
  end

  def apply_event(s, {phase, id}), do: apply_event(s, {phase, id, :ok})

  def apply_event(s, {phase, id, fault})
      when phase in [:commit, :activate, :collect, :abandon] and
             fault in [:ok, :lost_before, :lost_after, :unavailable] do
    key = {s.domain, id, phase}

    cond do
      not Map.has_key?(s.plans, id) or Map.has_key?(s.log, key) ->
        {:denied, s}

      fault == :lost_before ->
        {:unknown, %{s | gate: {id, phase}}}

      true ->
        {reply, next} =
          if fault == :unavailable, do: {:unavailable, s}, else: mutate(s, id, phase, s.plans[id])

        record = if match?({:collected, _}, reply), do: :collected, else: reply
        next = put_in(next.log[key], record)
        if fault == :lost_after, do: {:unknown, %{next | gate: {id, phase}}}, else: {reply, next}
    end
  end

  def apply_event(s, _), do: {:denied, s}

  defp discard(s), do: %{s | gate: :closed, row: nil, plans: %{}, log: %{}}
  defp write(s, row), do: %{s | row: row, version: make_ref(), writes: s.writes + 1}

  # Family revocation follows the current family across version changes.
  defp mutate(s, _, :commit, %{until: t}) when t <= s.now, do: {:denied, s}

  defp mutate(%{row: %{family: family}} = s, _, :commit, %{action: :revoke, input: family}),
    do: {:invalidated, write(s, nil)}

  defp mutate(s, _, :commit, p) when p.version != s.version, do: {:denied, s}

  defp mutate(%{row: nil} = s, id, :commit, %{action: :issue, input: nil} = p),
    do: stage(s, id, p, make_ref(), s.now + 8000)

  defp mutate(
         %{row: %{status: :active, collected: true, marker: m} = row} = s,
         id,
         :commit,
         %{action: action, input: m} = p
       ) do
    case action do
      :renew -> {:renewed, write(s, %{row | idle: min(row.absolute, s.now + 2000)})}
      :rotate -> stage(s, id, p, row.family, row.absolute)
      :logout -> {:invalidated, write(s, nil)}
      _ -> {:denied, s}
    end
  end

  defp mutate(%{row: %{status: :pending, op: id} = row} = s, id, :activate, _) do
    next = write(s, %{row | status: :active})
    {:installed, %{next | installations: next.installations + 1}}
  end

  defp mutate(%{row: %{status: :pending, op: id}} = s, id, :abandon, _),
    do: {:abandoned, write(s, nil)}

  defp mutate(%{row: %{status: :active, op: id, collected: false} = row} = s, id, :collect, p)
       when p.until > s.now,
       do: {{:collected, row.marker}, put_in(s.row.collected, true)}

  defp mutate(s, _, _, _), do: {:denied, s}

  defp stage(s, id, p, family, absolute) do
    row = %{
      status: :pending,
      family: family,
      generation: make_ref(),
      op: id,
      marker: make_ref(),
      idle: min(s.now + 2000, absolute),
      absolute: absolute,
      until: p.until,
      collected: false
    }

    {:pending, write(s, row)}
  end
end

defmodule Ternlo.ProcessStore do
  @moduledoc false
  use GenServer

  def open do
    {:ok, pid} = GenServer.start(__MODULE__, self())
    pid
  end

  @impl true
  def init(owner) do
    {:ok,
     %{
       driver: owner,
       owner: Process.monitor(owner),
       epoch: make_ref(),
       serial: 0,
       clock: 0,
       session: nil,
       grants: %{},
       receipts: %{},
       deliveries: 0,
       writes: 0,
       waiting: nil
     }}
  end

  @impl true
  def handle_info({:DOWN, ref, :process, _, _}, %{owner: ref} = s), do: {:stop, :normal, s}
  @impl true
  def handle_call(_, {pid, _}, s) when pid != s.driver, do: {:reply, :denied, s}

  def handle_call({:authorization, {:bind, _}}, _, s)
      when not is_nil(s.waiting) or not is_map(s.session) or s.session.taken != true,
      do: {:reply, :denied, s}

  def handle_call({:authorization, event}, _, s) do
    {reply, next} =
      Ternlo.OfflineReceipt.step(s, s.clock, event, fn state, command ->
        execute(command, state)
      end)

    {:reply, reply, next}
  end

  def handle_call(_, _, %{authorization: _} = s), do: {:reply, :denied, s}

  def handle_call(event, _, s) do
    {response, state} = execute(event, s)
    {:reply, response, state}
  end

  # Sample in the serialized handler, after any mailbox delay.
  defp execute({:live, origin, until, runner, event}, s) do
    now = System.monotonic_time(:millisecond)

    case execute({:time, now - origin}, s) do
      {:ok, next} ->
        if now < until and Process.alive?(runner) and Process.alive?(s.driver),
          do: execute(event, next),
          else: {:denied, next}

      failure ->
        failure
    end
  end

  defp execute(:view, s) do
    status =
      cond do
        s.waiting == :closed -> :closed
        s.session == nil -> :empty
        s.session.installed -> :active
        true -> :pending
      end

    fields = Map.take(s.session || %{}, [:family, :generation, :idle, :absolute])

    {Map.merge(fields, %{
       domain: s.epoch,
       version: {s.epoch, s.serial},
       status: status,
       writes: s.writes,
       installations: s.deliveries
     }), s}
  end

  defp execute(_, %{waiting: :closed} = s), do: {:closed, s}
  defp execute({:outcome, g, phase}, s), do: {s.receipts[{s.epoch, g, phase}], s}

  defp execute({:lookup, g, phase, :unavailable}, %{waiting: {domain, g, phase}} = s)
       when domain == s.epoch, do: {:unknown, close_domain(s)}

  defp execute({:lookup, g, phase}, %{waiting: {domain, g, phase}} = s) when domain == s.epoch do
    case Map.fetch(s.receipts, s.waiting) do
      :error -> {:unknown, close_domain(s)}
      {:ok, answer} -> {answer, %{s | waiting: nil}}
    end
  end

  defp execute({:lookup, _, _}, s), do: {:denied, s}

  defp execute({:time, t}, s) do
    cond do
      not is_integer(t) or t < s.clock or t >= 10000 ->
        {:unavailable, close_domain(s)}

      is_nil(s.session) ->
        {:ok, %{s | clock: t}}

      true ->
        r = s.session
        limit = if r.installed, do: r.idle, else: min(r.limit, r.idle)
        changed = %{s | clock: t}
        {:ok, if(t < min(limit, r.absolute), do: changed, else: persist(changed, nil))}
    end
  end

  defp execute(_, s) when not is_nil(s.waiting), do: {:quarantined, s}

  defp execute({:plan, action, input}, s)
       when map_size(s.grants) < 32 and action in [:issue, :rotate, :renew, :logout, :revoke] do
    ref = make_ref()
    ticket = {action, input, s.serial, s.clock + 2000}
    {{:ok, ref}, %{s | grants: Map.put(s.grants, ref, ticket)}}
  end

  defp execute({phase, g}, s), do: execute({phase, g, :ok}, s)

  defp execute({phase, g, fault}, s)
       when phase in [:commit, :activate, :collect, :abandon] and
              fault in [:ok, :lost_before, :lost_after, :unavailable] do
    key = {s.epoch, g, phase}

    case Map.fetch(s.grants, g) do
      :error ->
        {:denied, s}

      _ when is_map_key(s.receipts, key) ->
        {:denied, s}

      _ when fault == :lost_before ->
        {:unknown, %{s | waiting: key}}

      {:ok, ticket} ->
        {result, updated} =
          case fault do
            :unavailable -> {:unavailable, s}
            _ -> transition(phase, g, ticket, s)
          end

        history =
          case result do
            {:collected, _} -> :collected
            r -> r
          end

        saved = %{updated | receipts: Map.put(updated.receipts, key, history)}
        if fault == :lost_after, do: {:unknown, %{saved | waiting: key}}, else: {result, saved}
    end
  end

  defp execute(_, s), do: {:denied, s}

  defp close_domain(s), do: %{s | waiting: :closed, session: nil, grants: %{}, receipts: %{}}
  defp persist(s, r), do: %{s | session: r, serial: s.serial + 1, writes: s.writes + 1}

  defp transition(:commit, g, {action, input, serial, limit}, s) do
    r = s.session

    cond do
      s.clock >= limit ->
        {:denied, s}

      action == :revoke and r != nil and r.family == input ->
        {:invalidated, persist(s, nil)}

      serial != s.serial ->
        {:denied, s}

      action == :issue and is_nil(input) and is_nil(r) ->
        replace(s, g, limit, make_ref(), s.clock + 8000)

      is_nil(r) or not r.installed or not r.taken or r.evidence != input ->
        {:denied, s}

      action == :logout ->
        {:invalidated, persist(s, nil)}

      action == :renew ->
        {:renewed, persist(s, %{r | idle: min(s.clock + 2000, r.absolute)})}

      action == :rotate ->
        replace(s, g, limit, r.family, r.absolute)

      true ->
        {:denied, s}
    end
  end

  defp transition(phase, g, _, s) do
    r = s.session

    cond do
      r == nil or r.id != g ->
        {:denied, s}

      phase == :abandon and not r.installed ->
        {:abandoned, persist(s, nil)}

      phase == :activate and not r.installed ->
        {:installed, persist(%{s | deliveries: s.deliveries + 1}, %{r | installed: true})}

      phase == :collect and r.installed and not r.taken and s.clock < r.limit ->
        {{:collected, r.evidence}, %{s | session: %{r | taken: true}}}

      true ->
        {:denied, s}
    end
  end

  defp replace(s, g, limit, family, absolute) do
    pending = %{
      family: family,
      generation: make_ref(),
      evidence: make_ref(),
      id: g,
      installed: false,
      taken: false,
      absolute: absolute,
      idle: min(absolute, s.clock + 2000),
      limit: limit
    }

    {:pending, persist(s, pending)}
  end
end

defmodule Ternlo.Lifecycle do
  @moduledoc false
  alias Ternlo.{ValueStore, ProcessStore}

  def open(:immutable), do: {:immutable, ValueStore.new()}
  def open(:process), do: {:process, ProcessStore.open()}
  def close({:immutable, _}), do: :ok

  def close({:process, pid}) do
    GenServer.stop(pid, :normal, 1000)
  catch
    :exit, {reason, _} when reason in [:noproc, :normal] -> :ok
  end

  def step({:immutable, s}, event) do
    {reply, next} = ValueStore.apply_event(s, event)
    {reply, {:immutable, next}}
  end

  def step({:process, pid} = store, event), do: {GenServer.call(pid, event, 1000), store}
  def view(store), do: elem(step(store, :view), 0)
  def outcome(store, op, phase), do: elem(step(store, {:outcome, op, phase}), 0)
end
