Code.require_file("cross_request.exs", __DIR__)

defmodule Ternlo.CheckedHandoff do
  @moduledoc "Checked forwarding to the offline handoff model in one disposable VM."
  alias Ternlo.CrossRequest, as: Model

  def issue(g), do: invoke(:issue, g)
  def verify(g), do: invoke(:verify, g)

  # Only a fresh local reference crosses the compiled boundary. A mismatched
  # invocation consumes the slot too. The owner alone holds the model.
  defp invoke(action, g) do
    case Process.delete(:handoff_slot) do
      {^action, ^g, owner, tag, until} when is_reference(g) ->
        send(owner, {tag, self(), :prepare})

        receive do
          {^tag, :committed} -> {:ok, :unit}
          {^tag, :denied} -> {:error, :Rejected}
        after
          remaining(until) -> exit(:timeout)
        end

      _ ->
        {:error, :Rejected}
    end
  end

  defp now, do: System.monotonic_time(:millisecond)
  defp remaining(until), do: max(0, until - now())

  def run(mode) when mode in ~w(valid missing unrelated transferred wrong_action revoked) do
    start = now()
    s = Model.new(self())
    {s, a, old, :issued} = request(s, start, :issue, :recipient, "valid", nil)
    %{writes: 2, deliveries: 1, pending: nil, handoff: nil, recipient: evidence} = s
    true = is_reference(evidence)

    input =
      case mode do
        "missing" -> nil
        "unrelated" -> make_ref()
        _ -> evidence
      end

    {s, b, _, result} = request(s, start, :verify, input, mode, old)
    true = a != b and not Process.alive?(a) and not Process.alive?(b)
    %{deliveries: 1, pending: nil, handoff: nil, closed: false} = s

    case {mode, result, s.writes} do
      {"valid", :verified, 3} -> :model_verified
      {"revoked", :denied, 3} when is_nil(s.row) -> :model_denied
      {m, :denied, 2} when m in ~w(missing unrelated transferred wrong_action) -> :model_denied
    end
  catch
    _, _ -> :model_failed
  end

  defp step(s, start, event, expected) do
    {^expected, next} = Model.step(s, now() - start, event)
    next
  end

  defp request(s, start, action, input, mode, previous) do
    tag = make_ref()
    owner = self()
    until = now() + 2000
    {pid, monitor} = spawn_monitor(fn -> runner(owner, tag, until) end)

    try do
      at = now()
      {{:ok, op}, s} = Model.step(s, at - start, {:grant, owner, pid, action, input, until - at})
      local = make_ref()
      arg = if mode == "transferred", do: previous, else: local
      call = if mode == "wrong_action", do: :issue, else: action
      send(pid, {tag, action, local, call, arg})
      {s, result} = exchange(s, start, pid, op, tag, action, mode, until)
      send(pid, {tag, :stop})

      receive do
        {:DOWN, ^monitor, :process, ^pid, :normal} ->
          true = now() < until
          {step(s, start, {:exit, pid}, :ok), pid, local, result}
      after
        remaining(until) -> exit(:timeout)
      end
    after
      if Process.alive?(pid), do: Process.exit(pid, :kill)
      Process.demonitor(monitor, [:flush])
    end
  end

  defp runner(owner, tag, until) do
    receive do
      {^tag, action, local, call, arg} ->
        Process.put(:handoff_slot, {action, local, owner, tag, until})
        result = apply(:app, call, [arg])
        nil = Process.delete(:handoff_slot)
        send(owner, {tag, self(), :returned, result})

        receive do
          {^tag, :stop} -> :ok
        after
          remaining(until) -> exit(:timeout)
        end
    after
      remaining(until) -> exit(:timeout)
    end
  end

  defp exchange(s, start, pid, op, tag, action, mode, until) do
    receive do
      {^tag, ^pid, :returned, {:error, :Rejected}} when mode in ~w(transferred wrong_action) ->
        {s, :denied}

      {^tag, ^pid, :prepare} ->
        s = step(s, start, {:begin, pid, op}, :pending)
        s = if mode == "revoked", do: step(s, start, {:revoke, self()}, :ok), else: s
        {outcome, s} = Model.step(s, now() - start, {:commit, pid, op})

        {receipt, expected} =
          case {action, outcome} do
            {:issue, :staged} -> {:committed, {:ok, :unit}}
            {:verify, :renewed} -> {:committed, {:ok, :unit}}
            {:verify, :denied} -> {:denied, {:error, :Rejected}}
          end

        send(pid, {tag, receipt})

        receive do
          {^tag, ^pid, :returned, ^expected} ->
            true = now() < until and Process.alive?(pid)
            finish(s, start, pid, op, outcome)
        after
          remaining(until) -> exit(:timeout)
        end
    after
      remaining(until) -> exit(:timeout)
    end
  end

  defp finish(s, start, pid, op, :staged) do
    next =
      s
      |> step(start, {:receipt, pid, op}, :committed)
      |> step(start, {:release, pid, op}, :delivered)
      |> step(start, {:ack, pid, op}, :ok)

    {next, :issued}
  end

  defp finish(s, start, pid, op, :renewed) do
    next =
      s
      |> step(start, {:receipt, pid, op}, :committed)
      |> step(start, {:decide, pid, op}, :verified)

    {next, :verified}
  end

  defp finish(s, start, pid, op, :denied) do
    {step(s, start, {:receipt, pid, op}, :uncommitted), :denied}
  end
end
