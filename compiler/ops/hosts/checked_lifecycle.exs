Code.require_file("lifecycle.exs", __DIR__)

defmodule Ternlo.CheckedLifecycle do
  @moduledoc "Disposable checked trace. Only the owner sees synthetic evidence and store state."
  alias Ternlo.Lifecycle, as: L

  def issue(g), do: invoke(:issue, g)
  def verify(g), do: invoke(:verify, g)
  def rotate(g), do: invoke(:rotate, g)
  def logout(g), do: invoke(:logout, g)

  defp invoke(action, g) do
    case Process.delete(:lifecycle_slot) do
      {^action, ^g, owner, tag} when is_reference(g) ->
        send(owner, {tag, self(), :ready})

        receive do
          {^tag, :accepted} -> {:ok, :unit}
          {^tag, :denied} -> {:error, :Rejected}
        after
          2000 -> exit(:timeout)
        end

      _ ->
        {:error, :Rejected}
    end
  end

  def run(store) do
    initial = L.open(store)

    try do
      initial |> logout_trace() |> revoke_trace()
      :model_lifecycle_verified
    after
      L.close(initial)
    end
  catch
    _, _ -> :model_failed
  end

  defp logout_trace(s) do
    {s, old} = request(s, :issue, nil, :pending)

    %{
      status: :active,
      writes: 2,
      installations: 1,
      family: family,
      generation: first,
      absolute: limit
    } = L.view(s)

    {:ok, s} = L.step(s, {:time, 100})
    {s, current} = request(s, :rotate, old, :pending)

    %{
      status: :active,
      writes: 4,
      installations: 2,
      family: ^family,
      generation: second,
      absolute: ^limit
    } = rotated = L.view(s)

    true = first != second and old != current
    {s, nil} = request(s, :verify, old, :denied)
    ^rotated = L.view(s)
    {:ok, s} = L.step(s, {:time, 200})
    {s, nil} = request(s, :verify, current, :renewed)
    %{generation: ^second, idle: 2200, absolute: ^limit, writes: 5, installations: 2} = L.view(s)
    {s, nil} = request(s, :logout, current, :invalidated)
    %{status: :empty, writes: 6, installations: 2} = empty = L.view(s)
    {s, nil} = request(s, :verify, current, :denied)
    ^empty = L.view(s)
    s
  end

  # Owner decisions follow the family through rotation but stop at reissuance.
  defp revoke_trace(s) do
    {s, old} = request(s, :issue, nil, :pending)
    family = L.view(s).family
    {{:ok, revoke}, s} = L.step(s, {:plan, :revoke, family})
    {{:ok, late}, s} = L.step(s, {:plan, :revoke, family})
    {s, current} = request(s, :rotate, old, :pending)
    {:invalidated, s} = L.step(s, {:commit, revoke})
    {s, nil} = request(s, :verify, current, :denied)
    {s, fresh} = request(s, :issue, nil, :pending)
    active = L.view(s)
    true = active.family != family
    {:denied, s} = L.step(s, {:commit, late})
    ^active = L.view(s)
    {_, nil} = request(s, :verify, fresh, :renewed)
    :ok
  end

  defp request(s, action, input, expected) do
    event = if action == :verify, do: :renew, else: action
    {{:ok, id}, s} = L.step(s, {:plan, event, input})
    owner = self()
    tag = make_ref()

    {runner, ref} =
      spawn_monitor(fn ->
        grant = make_ref()
        Process.put(:lifecycle_slot, {action, grant, owner, tag})
        result = apply(:app, action, [grant])
        nil = Process.delete(:lifecycle_slot)
        send(owner, {tag, self(), result})
      end)

    receive do
      {^tag, ^runner, :ready} -> :ok
      {:DOWN, ^ref, :process, ^runner, _} -> exit(:failed)
    after
      2000 -> exit(:timeout)
    end

    {^expected, s} = L.step(s, {:commit, id})
    ^expected = L.outcome(s, id, :commit)

    {reply, result} =
      if expected == :denied, do: {:denied, {:error, :Rejected}}, else: {:accepted, {:ok, :unit}}

    send(runner, {tag, reply})

    receive do
      {^tag, ^runner, ^result} -> :ok
      {:DOWN, ^ref, :process, ^runner, _} -> exit(:failed)
    after
      2000 -> exit(:timeout)
    end

    receive do
      {:DOWN, ^ref, :process, ^runner, :normal} -> :ok
    after
      2000 -> exit(:timeout)
    end

    if expected == :pending do
      {:installed, s} = L.step(s, {:activate, id})
      {{:collected, marker}, s} = L.step(s, {:collect, id})
      true = is_reference(marker)
      {s, marker}
    else
      {s, nil}
    end
  end
end
