defmodule Ternlo.OTPVault do
  @moduledoc false

  # Only the provider holds a live table. The deterministic tests use a
  # separate table with fixed markers. Never send either table in a reply.
  # Only the provider constructs the live call. No callback is accepted on
  # its message interface. Exercise the error mapping separately in tests.
  def protect(v, operation) do
    operation.()
  catch
    _, _ -> {:unavailable, v}
  end

  def empty, do: %{records: %{}, recipient: %{}, seen: MapSet.new()}

  def stage(v, job, action, <<_::256>> = bytes) when action in [:issue, :rotate, :proof] do
    <<_::256>> = digest = :crypto.hash(:sha256, bytes)
    purpose = if action == :proof, do: :proof, else: :session

    cond do
      MapSet.member?(v.seen, digest) ->
        {:collision, v}

      Map.has_key?(v.records, job) or MapSet.size(v.seen) >= 32 ->
        {:unavailable, v}

      true ->
        {:staged,
         %{
           records: Map.put(v.records, job, {purpose, digest}),
           recipient: Map.put(v.recipient, job, bytes),
           seen: MapSet.put(v.seen, digest)
         }}
    end
  end

  def stage(v, _, _, _), do: {:unavailable, v}

  def compare(v, expected, purpose, <<_::256>> = presented) do
    case v.records[expected] do
      {^purpose, <<_::256>> = digest} ->
        case :crypto.hash(:sha256, presented) do
          <<_::256>> = actual ->
            if :crypto.hash_equals(digest, actual), do: :verified, else: :rejected

          _ ->
            :unavailable
        end

      {other, _} when other != purpose ->
        :rejected

      _ ->
        :unavailable
    end
  end

  def compare(_, _, _, _), do: :rejected

  def prune(v, live) do
    %{v | records: Map.take(v.records, live), recipient: Map.take(v.recipient, live)}
  end
end

defmodule Ternlo.OTPProvider do
  @moduledoc false
  use GenServer
  alias Ternlo.OTPVault, as: Vault

  def start_link(key), do: GenServer.start_link(__MODULE__, {self(), key})

  @impl true
  def init({broker, key}) do
    :erlang.process_flag(:sensitive, true)

    if Code.ensure_loaded?(:crypto) and
         function_exported?(:crypto, :strong_rand_bytes, 1) and
         function_exported?(:crypto, :hash_equals, 2) and
         function_exported?(:crypto, :hash, 2) do
      {:ok, %{broker: broker, key: key, monitor: Process.monitor(broker), vault: Vault.empty()}}
    else
      {:stop, :unavailable}
    end
  end

  @impl true
  def format_status(_), do: %{state: :redacted}

  @impl true
  def handle_call(_, _, s), do: {:reply, :denied, s}
  @impl true
  def handle_cast(_, s), do: {:noreply, s}

  @impl true
  def handle_info({:DOWN, m, :process, _, _}, %{monitor: m} = s), do: {:stop, :normal, s}

  def handle_info({:work, key, job, action, input}, %{key: key} = s) do
    {result, v} = Vault.protect(s.vault, fn -> perform(s.vault, job, action, input) end)
    send(s.broker, {:done, key, job, action, result})
    {:noreply, %{s | vault: v}}
  end

  # All commands come from one sender. Pruning is ordered after preparation,
  # even if the broker fenced the job before learning its outcome.
  def handle_info({:prune, key, tag, job, live}, %{key: key} = s) do
    v = Vault.prune(s.vault, live)
    send(s.broker, {:drained, key, tag, job, map_size(v.records)})
    {:noreply, %{s | vault: v}}
  end

  def handle_info(_, s), do: {:noreply, s}

  defp perform(v, job, action, input) do
    case {action, input} do
      {:issue, {:handoff, source}} when is_reference(source) and source != job ->
        # The new profile gives the synthetic recipient a separate lookup key.
        case Vault.stage(v, job, :issue, :crypto.strong_rand_bytes(32)) do
          {:staged, next} ->
            {bytes, rest} = Map.pop!(next.recipient, job)
            false = Map.has_key?(rest, source)
            {:staged, %{next | recipient: Map.put(rest, source, bytes)}}

          other ->
            other
        end

      {:verify_handoff, {expected, source}} ->
        {Vault.compare(v, expected, :session, Map.get(v.recipient, source)), v}

      {a, nil} when a in [:issue, :rotate, :proof] ->
        Vault.stage(v, job, a, :crypto.strong_rand_bytes(32))

      {a, {expected, source}} when a in [:verify, :verify_proof] ->
        purpose = if a == :verify, do: :session, else: :proof
        {Vault.compare(v, expected, purpose, Map.fetch!(v.recipient, source)), v}

      {:logout, nil} ->
        {:verified, v}

      _ ->
        {:unavailable, v}
    end
  end
end
