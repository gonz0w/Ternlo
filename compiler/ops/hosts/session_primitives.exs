defmodule Ternlo.SessionPrimitives do
  @moduledoc """
  Development-only host binding. One disposable, trusted owner process per
  session domain. No package permission or caller-supplied implementation.
  The owner keeps one pending delivery or one verifier until invalidation.
  """

  def version, do: {:session_host, 1}

  def open(recipient, channel)
      when is_pid(recipient) and node(recipient) == node() and is_reference(channel) do
    if recipient != self() and Process.alive?(recipient) and
         Process.get(__MODULE__) == nil and Code.ensure_loaded?(:crypto) and
         function_exported?(:crypto, :strong_rand_bytes, 1) and
         function_exported?(:crypto, :hash_equals, 2) do
      :erlang.process_flag(:sensitive, true)
      cap = make_ref()
      Process.put(__MODULE__, {cap, recipient, channel, System.monotonic_time(:millisecond), nil})
      {:ok, cap}
    else
      :unavailable
    end
  end

  def now(cap) do
    case Process.get(__MODULE__) do
      {^cap, _, _, origin, _} -> System.monotonic_time(:millisecond) - origin
      _ -> :unavailable
    end
  end

  # Convert the caller's absolute VM deadline without restarting its budget.
  def deadline(cap, limit) when is_integer(limit) do
    case Process.get(__MODULE__) do
      {^cap, _, _, origin, _} -> limit - origin
      _ -> :unavailable
    end
  end

  defp timely?(cap, deadline) when is_integer(deadline) do
    case now(cap) do
      n when is_integer(n) -> n < deadline and deadline - n <= 2000
      _ -> false
    end
  end

  defp timely?(_, _), do: false

  def stage(cap, deadline) do
    with true <- timely?(cap, deadline),
         <<_::256>> = bytes <- :crypto.strong_rand_bytes(32),
         digest = :crypto.hash(:sha256, bytes),
         true <- timely?(cap, deadline) do
      slot = make_ref()
      put_slot({slot, digest, bytes, deadline})
      {:ok, slot}
    else
      false -> :denied
      _ -> :unavailable
    end
  catch
    _, _ -> :unavailable
  end

  def invalidate(cap) do
    case Process.get(__MODULE__) do
      {^cap, _, _, _, _} -> put_slot(nil)
      _ -> :denied
    end
  end

  defp put_slot(slot) do
    Process.put(__MODULE__, put_elem(Process.get(__MODULE__), 4, slot))
    :ok
  end

  def collect(cap, slot, deadline) do
    with {^cap, recipient, channel, _, {^slot, digest, <<_::256>> = bytes, original}} <-
           Process.get(__MODULE__),
         true <- is_integer(deadline) and deadline <= original,
         true <- timely?(cap, deadline) do
      # Consume the delivery before sending. Never resend on acknowledgement loss.
      put_slot(nil)
      nonce = make_ref()
      send(recipient, {channel, :deliver, self(), nonce, bytes})

      receive do
        {^nonce, :collected} ->
          if timely?(cap, deadline), do: put_slot({slot, digest, nil}), else: :unknown
      after
        max(0, deadline - now(cap)) -> :unknown
      end
    else
      _ -> :denied
    end
  end

  def present(cap, slot, deadline) do
    with {^cap, recipient, channel, _, {^slot, digest, nil}} <- Process.get(__MODULE__),
         true <- timely?(cap, deadline) do
      nonce = make_ref()
      send(recipient, {channel, :present, self(), nonce})

      receive do
        {^nonce, <<_::256>> = bytes} ->
          if :crypto.hash_equals(digest, :crypto.hash(:sha256, bytes)) and
               timely?(cap, deadline), do: :ok, else: :denied

        {^nonce, _} ->
          :denied
      after
        max(0, deadline - now(cap)) -> :unavailable
      end
    else
      _ -> :denied
    end
  catch
    _, _ -> :unavailable
  end
end
