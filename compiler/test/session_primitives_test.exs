Code.require_file("../ops/hosts/session_primitives.exs", __DIR__)

defmodule Ternlo.SessionPrimitivesTest do
  use ExUnit.Case
  alias Ternlo.SessionPrimitives, as: P

  test "one-time handoff, fresh challenge, owner isolation and invalidation" do
    channel = make_ref()
    recipient = spawn_link(fn -> receive_token(channel) end)
    {:ok, cap} = P.open(recipient, channel)
    deadline = P.now(cap) + 2000
    {:ok, slot} = P.stage(cap, deadline)
    assert P.present(cap, slot, deadline) == :denied
    assert P.collect(cap, slot, deadline) == :ok
    assert P.collect(cap, slot, deadline) == :denied
    assert P.present(cap, slot, deadline) == :ok
    assert Task.await(Task.async(fn -> P.present(cap, slot, deadline) end)) == :denied
    assert P.present(cap, slot, P.now(cap)) == :denied
    :ok = P.invalidate(cap)
    assert P.present(cap, slot, deadline) == :denied
    send(recipient, :stop)
  end

  test "delivery cannot outlive the original preparation budget" do
    channel = make_ref()
    recipient = spawn_link(fn -> receive_token(channel) end)
    {:ok, cap} = P.open(recipient, channel)
    original = P.now(cap) + 1000
    {:ok, slot} = P.stage(cap, original)
    assert P.collect(cap, slot, original + 1) == :denied
    send(recipient, :stop)
  end

  test "a wrong presentation is denied even after acknowledgement" do
    channel = make_ref()

    recipient =
      spawn_link(fn ->
        receive do
          {^channel, :deliver, owner, nonce, <<first, rest::binary>>} ->
            send(owner, {nonce, :collected})

            receive do
              {^channel, :present, ^owner, challenge} ->
                send(owner, {challenge, <<Bitwise.bxor(first, 1), rest::binary>>})
            end
        end
      end)

    {:ok, cap} = P.open(recipient, channel)
    deadline = P.now(cap) + 2000
    {:ok, slot} = P.stage(cap, deadline)
    assert P.collect(cap, slot, deadline) == :ok
    assert P.present(cap, slot, deadline) == :denied
  end

  test "a queued request retains its original absolute deadline" do
    recipient =
      spawn_link(fn ->
        receive do
          :stop -> :ok
        end
      end)

    {:ok, cap} = P.open(recipient, make_ref())
    expired = System.monotonic_time(:millisecond) - 1
    assert P.stage(cap, P.deadline(cap, expired)) == :denied
    limit = expired + 1000
    first = P.deadline(cap, limit)
    assert is_integer(first)
    assert P.deadline(cap, limit) == first
    assert P.deadline(make_ref(), limit) == :unavailable
    send(recipient, :stop)
  end

  defp receive_token(channel) do
    receive do
      :stop ->
        :ok

      {^channel, :deliver, owner, nonce, <<_::256>> = token} ->
        send(owner, {nonce, :collected})

        receive do
          {^channel, :present, ^owner, challenge} -> send(owner, {challenge, token})
        end

        receive do
          :stop -> :ok
        end
    end
  end
end
