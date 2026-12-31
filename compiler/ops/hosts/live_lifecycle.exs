Code.require_file("lifecycle.exs", __DIR__)
Code.require_file("otp_provider.exs", __DIR__)

defmodule Ternlo.LiveLifecycle do
  @moduledoc "Private, single-flight checked OTP lifecycle experiment."
  alias Ternlo.Lifecycle, as: L
  alias Ternlo.OTPProvider

  defp now, do: System.monotonic_time(:millisecond)
  defp left(limit), do: max(0, limit - now())

  def issue(g), do: invoke(:issue, g)
  def rotate(g), do: invoke(:rotate, g)
  def verify(g), do: invoke(:verify, g)
  def logout(g), do: invoke(:logout, g)

  defp invoke(action, g) do
    case Process.delete(:live_lifecycle) do
      {^action, ^g, owner, tag, id, limit} when is_reference(g) ->
        send(owner, {tag, self(), id, action})

        receive do
          {^tag, ^id, receipt} ->
            Process.put(:observed, {g, id, receipt})

            case receipt do
              :denied -> {:error, :Rejected}
              :unavailable -> {:error, :Unavailable}
              :unknown -> {:error, :UnknownOutcome}
              ok when ok in [:pending, :renewed, :invalidated] -> {:ok, :unit}
            end
        after
          left(limit) -> exit(:timeout)
        end

      _ ->
        {:error, :Rejected}
    end
  end

  # The watchdog never blocks in a store or provider call. Each child is
  # linked to its owner or monitors it. The VM runs only this experiment.
  def run(backend, scenario) do
    {pid, ref} =
      spawn_monitor(fn ->
        try do
          trace(backend, scenario)
          exit(:live_lifecycle_verified)
        catch
          :exit, reason
          when reason in [:live_lifecycle_verified, :committed_undelivered, :unknown] ->
            exit(reason)

          _, _ ->
            exit(:incomplete)
        end
      end)

    receive do
      {:DOWN, ^ref, :process, ^pid, reason}
      when reason in [:live_lifecycle_verified, :committed_undelivered, :unknown] ->
        reason

      {:DOWN, ^ref, :process, ^pid, _} ->
        :incomplete
    after
      10000 ->
        Process.exit(pid, :kill)
        :incomplete
    end
  end

  defp trace(backend, scenario) do
    key = make_ref()
    {:ok, p} = OTPProvider.start_link(key)
    store = L.open(backend)

    s = %{
      store: store,
      origin: now(),
      provider: p,
      key: key,
      active: nil,
      comparisons: 0,
      stages: 0,
      drains: 0
    }

    try do
      if scenario != :trace do
        request(s, :issue, nil, :pending, scenario)
        exit(:unexpected_delivery)
      end

      {s, old} = request(s, :issue, nil, :pending)

      %{writes: 2, installations: 1, family: family, generation: first, absolute: absolute} =
        original = L.view(s.store)

      {s, nil} = request(s, :rotate, old, :unavailable, :fail_preparation)
      ^original = L.view(s.store)
      {s, current} = request(s, :rotate, old, :pending)

      %{writes: 4, installations: 2, family: ^family, generation: second, absolute: ^absolute} =
        rotated = L.view(s.store)

      true = first != second and old != current
      {s, nil} = request(s, :verify, old, :denied)
      {s, nil} = request(s, :rotate, old, :denied)
      {s, nil} = request(s, :logout, old, :denied)
      ^rotated = L.view(s.store)
      {s, :verified} = request(s, :verify, current, :renewed)
      %{writes: 5, generation: ^second} = L.view(s.store)
      {s, nil} = request(s, :logout, current, :invalidated)
      {s, nil} = request(s, :verify, current, :denied)
      %{status: :empty, writes: 6, installations: 2} = L.view(s.store)
      %{comparisons: 8, stages: 2, drains: 9, active: nil} = s

      {s, old} = request(s, :issue, nil, :pending)
      {s, nil} = request(s, :rotate, old, :pending, :runner_loss)
      %{status: :empty, writes: 10, installations: 3} = L.view(s.store)
      {s, nil} = request(s, :verify, old, :denied)
      {s, old} = request(s, :issue, nil, :pending)
      {s, nil} = request(s, :rotate, old, :pending, :revoke_pending)
      %{status: :empty, writes: 14, installations: 4} = L.view(s.store)
      {s, old} = request(s, :issue, nil, :pending)
      {s, :denied} = request(s, :verify, old, :renewed, :revoke_after)
      %{status: :empty, writes: 18, installations: 5} = L.view(s.store)
      {s, fresh} = request(s, :issue, nil, :pending)
      {s, nil} = request(s, :logout, fresh, :invalidated, :lost_after)
      %{status: :empty, writes: 21, installations: 6} = L.view(s.store)
      %{active: nil, drains: 18} = s
    after
      L.close(store)

      if Process.alive?(p),
        do: :ok = GenServer.stop(p, :normal, 1000),
        else: true = scenario == :provider_loss
    end
  end

  defp request(s, action, input, expected, mode \\ :normal) do
    limit = now() + 2000
    owner = self()
    tag = make_ref()
    {pid, m} = :erlang.spawn_opt(fn -> runner(owner, tag, action, limit) end, [:link, :monitor])
    op = if action == :verify, do: :renew, else: action
    {{:ok, id}, s} = step(s, pid, limit, {:plan, op, input})
    send(pid, {tag, id})

    receive do
      {^tag, ^pid, ^id, ^action} -> :ok
    after
      left(limit) -> exit(:timeout)
    end

    {prepared, s, candidate} = prepare(s, id, action, input, limit, mode)

    binding = {pid, m, tag, id, limit}
    if mode == :store_loss and prepared == :ready, do: lose_store(s, binding)

    {receipt, s} =
      case prepared do
        :ready ->
          fault = if mode == :lost_after, do: :lost_after, else: :ok
          step(s, pid, limit, {:commit, id, fault})

        error ->
          {error, s}
      end

    case receipt do
      :unknown ->
        {:invalidated, store} = L.step(s.store, {:lookup, id, :commit})
        :invalidated = expected
        finish_runner(pid, m, tag, id, :unknown, limit)
        {drain(%{s | store: store, active: nil}, id), nil}

      ^expected ->
        recorded = L.outcome(s.store, id, :commit)

        if receipt in [:denied, :unavailable] do
          true = is_nil(recorded)
        else
          ^receipt = recorded
        end

        complete(s, binding, receipt, candidate, mode)
    end
  end

  # Interrupt a submitted operation without inferring its outcome from
  # the missing reply. This domain has no surviving receipt authority.
  defp lose_store(s, {pid, m, tag, id, limit}) do
    {:process, store} = s.store
    :ok = :sys.suspend(store)
    req = :gen_server.send_request(store, {:live, s.origin, limit, pid, {:commit, id}})
    Process.exit(store, :kill)
    {:error, {:killed, _}} = :gen_server.receive_response(req, left(limit))
    finish_runner(pid, m, tag, id, :unknown, limit)
    drain(s, id)
    exit(:unknown)
  end

  defp complete(s, {pid, m, tag, id, limit}, :pending, _, :provider_loss) do
    Process.unlink(s.provider)
    monitor = Process.monitor(s.provider)
    Process.exit(s.provider, :kill)

    receive do
      {:DOWN, ^monitor, :process, _, :killed} -> :ok
    after
      left(limit) -> exit(:timeout)
    end

    finish_runner(pid, m, tag, id, :pending, limit)
    {:abandoned, s} = step(s, self(), limit, {:abandon, id})
    %{status: :empty, writes: 2, installations: 0} = L.view(s.store)
    exit(:committed_undelivered)
  end

  defp complete(s, {pid, m, _, id, limit}, :pending, _, :runner_loss) do
    Process.unlink(pid)
    Process.exit(pid, :kill)

    receive do
      {:DOWN, ^m, :process, ^pid, :killed} -> :ok
    after
      left(limit) -> exit(:timeout)
    end

    {:abandoned, s} = step(s, self(), limit, {:abandon, id})
    {drain(%{s | active: nil}, id), nil}
  end

  defp complete(s, {pid, m, tag, id, limit}, receipt, candidate, mode) do
    version = L.view(s.store).version
    s = if mode in [:revoke_pending, :revoke_after], do: revoke(s, limit), else: s

    send(pid, {tag, id, receipt})
    await_result(pid, m, tag, id, receipt, limit)
    {s, result} = decide(s, pid, limit, id, receipt, candidate, {mode, version})
    send(pid, {tag, :done})
    stopped(pid, m, limit)
    {drain(s, id), result}
  end

  defp step(s, pid, limit, event) do
    {reply, store} = L.step(s.store, {:live, s.origin, limit, pid, event})
    {reply, %{s | store: store}}
  end

  defp revoke(s, limit) do
    family = L.view(s.store).family
    {{:ok, id}, s} = step(s, self(), limit, {:plan, :revoke, family})
    {:invalidated, s} = step(s, self(), limit, {:commit, id})
    %{s | active: nil}
  end

  defp decide(s, pid, limit, id, :pending, source, {mode, _}) do
    case step(s, pid, limit, {:activate, id}) do
      {:denied, s} when mode == :revoke_pending ->
        {s, nil}

      {:installed, s} when mode == :normal ->
        {{:collected, marker}, s} = step(s, pid, limit, {:collect, id})
        {%{s | active: {id, source, marker}}, marker}
    end
  end

  defp decide(s, pid, limit, id, :renewed, _, {_mode, version}) do
    # The receipt survives revocation. Only a timely, current view grants access.
    :renewed = L.outcome(s.store, id, :commit)

    case step(s, pid, limit, :view) do
      {%{status: :active, version: ^version}, next} -> {next, :verified}
      {_, next} -> {next, :denied}
    end
  end

  defp decide(s, _, _, _, :invalidated, _, _), do: {%{s | active: nil}, nil}
  defp decide(s, _, _, _, result, _, _) when result in [:denied, :unavailable], do: {s, nil}

  defp runner(owner, tag, action, limit) do
    receive do
      {^tag, id} ->
        g = make_ref()
        Process.put(:live_lifecycle, {action, g, owner, tag, id, limit})
        returned = apply(:app, action, [g])
        nil = Process.delete(:live_lifecycle)
        {^g, ^id, receipt} = Process.delete(:observed)
        send(owner, {tag, self(), id, receipt, returned})

        receive do
          {^tag, :done} -> :ok
        after
          left(limit) -> exit(:timeout)
        end
    after
      left(limit) -> exit(:timeout)
    end
  end

  defp finish_runner(pid, m, tag, id, receipt, limit) do
    send(pid, {tag, id, receipt})
    await_result(pid, m, tag, id, receipt, limit)
    send(pid, {tag, :done})
    stopped(pid, m, limit)
  end

  defp await_result(pid, m, tag, id, receipt, limit) do
    expected =
      case receipt do
        :denied -> {:error, :Rejected}
        :unavailable -> {:error, :Unavailable}
        :unknown -> {:error, :UnknownOutcome}
        _ -> {:ok, :unit}
      end

    receive do
      {^tag, ^pid, ^id, ^receipt, ^expected} -> true = now() < limit
      {:DOWN, ^m, :process, ^pid, _} -> exit(:lost)
    after
      left(limit) -> exit(:timeout)
    end
  end

  defp stopped(pid, m, limit) do
    receive do
      {:DOWN, ^m, :process, ^pid, :normal} -> true = now() < limit
    after
      left(limit) -> exit(:timeout)
    end
  end

  defp prepare(s, id, :issue, nil, limit, _), do: stage(s, id, limit)

  defp prepare(s, id, action, input, limit, mode) do
    {expected, source} =
      case s.active do
        {job, source, ^input} -> {job, source}
        {job, _, _} -> {job, make_ref()}
        nil -> {make_ref(), make_ref()}
      end

    result = work(s, id, :verify_handoff, {expected, source}, limit)
    s = %{s | comparisons: s.comparisons + 1}

    case result do
      :unavailable -> {:unavailable, s, nil}
      :rejected -> {:denied, s, nil}
      :verified when mode == :fail_preparation -> {:unavailable, s, nil}
      :verified when action == :rotate -> stage(s, id, limit)
      :verified -> {:ready, s, nil}
    end
  end

  defp stage(s, id, limit) do
    source = make_ref()

    case work(s, id, :issue, {:handoff, source}, limit) do
      :staged -> {:ready, %{s | stages: s.stages + 1}, source}
      failure when failure in [:unavailable, :collision] -> {:unavailable, s, nil}
    end
  end

  defp work(%{key: key, provider: p}, id, action, input, limit) do
    true = now() < limit
    send(p, {:work, key, id, action, input})

    receive do
      {:done, ^key, ^id, ^action, result} -> result
    after
      left(limit) -> exit(:timeout)
    end
  end

  defp drain(%{key: key, provider: p} = s, id) do
    tag = make_ref()

    {live, count} =
      case s.active do
        nil -> {[], 0}
        {job, source, _} -> {[job, source], 1}
      end

    send(p, {:prune, key, tag, id, live})

    receive do
      {:drained, ^key, ^tag, ^id, ^count} -> %{s | drains: s.drains + 1}
    after
      1000 -> exit(:drain_failed)
    end
  end
end
