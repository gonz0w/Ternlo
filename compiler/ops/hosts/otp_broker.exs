Code.require_file("otp_provider.exs", __DIR__)
Code.require_file("otp_domain.exs", __DIR__)

defmodule Ternlo.OTPBroker do
  @moduledoc """
  Local experiment only. One trusted BEAM domain, synthetic recipient and
  fixed OTP backend. The owner grants one action to a local process.
  """
  use GenServer
  alias Ternlo.{OTPDomain, OTPProvider}

  def open, do: GenServer.start(__MODULE__, self())
  def close(b), do: call(b, :close)
  def finish(b), do: call(b, :finish)
  def grant_until(b, pid, action, until), do: call(b, {:grant_until, pid, action, until})
  def grant(b, pid, action, ms), do: call(b, {:grant, pid, action, ms})
  def prepare(b, r, store, action), do: call(b, {:prepare, r, store, action})
  def release(b, r), do: call(b, {:release, r})
  def fence(b, r, reason), do: call(b, {:fence, r, reason})
  def receipt(b, r), do: call(b, {:receipt, r})
  def stats(b), do: call(b, :stats)

  defp call(b, event) do
    GenServer.call(b, event, 2000)
  catch
    :exit, _ -> :unavailable
  end

  defp now, do: System.monotonic_time(:millisecond)

  @impl true
  def init(owner) do
    Process.flag(:trap_exit, true)
    key = make_ref()

    case OTPProvider.start_link(key) do
      {:ok, p} ->
        {:ok,
         %{
           owner: Process.monitor(owner),
           provider: Process.monitor(p),
           state: OTPDomain.new(owner, p, key, now()),
           timer: nil
         }}

      _ ->
        {:stop, :unavailable}
    end
  end

  @impl true
  def format_status(_), do: %{state: :redacted}

  @impl true
  def handle_call(:close, {pid, _}, %{state: %{owner: pid}} = s), do: {:stop, :normal, :ok, s}

  # Successful verification requires a final domain check and cooperative
  # provider shutdown. A killed provider is never a successful acknowledgement.
  def handle_call(:finish, {pid, _}, %{state: %{owner: pid}} = s) do
    {_, next} = drive(s, :tick)

    case next.state do
      %{available: true, pending: nil, drain: nil, provider: provider} ->
        reply =
          try do
            GenServer.stop(provider, :normal, 500)
          catch
            :exit, _ -> :unavailable
          end

        {:stop, :normal, reply, next}

      _ ->
        {:reply, :unavailable, next}
    end
  end

  def handle_call(event, {pid, _}, s) do
    {reply, next} = drive(s, {:call, pid, event})
    {:reply, reply, next}
  end

  @impl true
  def handle_cast(_, s), do: {:noreply, s}

  @impl true
  def handle_info({:DOWN, m, :process, _, _}, %{owner: m} = s), do: {:stop, :normal, s}

  def handle_info({:timeout, t, :wake}, %{timer: {t, _}} = s),
    do: advance(%{s | timer: nil}, :tick)

  def handle_info({:timeout, _, :wake}, s), do: {:noreply, s}
  def handle_info({:done, _, _, _, _} = event, s), do: advance(s, event)
  def handle_info({:drained, _, _, _, _} = event, s), do: advance(s, event)
  def handle_info({:DOWN, _, :process, _, _}, s), do: advance(s, :tick)
  def handle_info(_, s), do: {:noreply, s}

  defp advance(s, event) do
    {_, next} = drive(s, event)
    {:noreply, next}
  end

  defp drive(s, event) do
    if Process.alive?(s.state.owner) do
      {reply, state} = OTPDomain.step(s.state, now(), event)

      if s.state.available and not state.available do
        Process.exit(state.provider, :kill)
        send(state.owner, :domain_lost)
      end

      {reply, schedule(%{s | state: state}, OTPDomain.deadline(state))}
    else
      Process.exit(s.state.provider, :kill)
      {:unavailable, s}
    end
  end

  defp schedule(%{timer: {_, until}} = s, until), do: s

  defp schedule(s, until) do
    if s.timer, do: Process.cancel_timer(elem(s.timer, 0))
    timer = if until, do: {:erlang.start_timer(max(0, until - now()), self(), :wake), until}
    %{s | timer: timer}
  end

  @impl true
  def terminate(_, s) do
    if s.timer, do: Process.cancel_timer(elem(s.timer, 0))
    Process.exit(s.state.provider, :kill)
    :ok
  end
end
