Code.require_file("../ops/hosts/lifecycle.exs", __DIR__)

defmodule Ternlo.OfflineReceiptTest do
  use ExUnit.Case, async: true
  alias Ternlo.Lifecycle, as: L

  defp step(s, event, expected) do
    {reply, next} = L.step(s, {:authorization, event})
    assert reply == expected
    next
  end

  defp read(s, event), do: elem(L.step(s, {:authorization, event}), 0)
  defp stats(s), do: read(s, :stats)
  defp receipt(s, id, phase), do: read(s, {:receipt, id, phase})

  defp caller(identity), do: Map.merge(identity, %{caller: make_ref(), runner: make_ref()})

  defp grant(s, c, marker) do
    {{:ok, id, tag}, s} = L.step(s, {:authorization, {:grant, c, marker}})
    {s, id, tag}
  end

  defp renew(s, c, marker) do
    {s, id, tag} = grant(s, c, marker)
    {step(s, {:renew, id, c, :ok}, :renewed), id, tag}
  end

  defp ready(s, c, marker) do
    {s, id, tag} = renew(s, c, marker)
    s = step(s, {:returned, id, c, {:ok, :unit}}, :observed)
    {step(s, {:drained, id, tag, :ok}, :ready), id}
  end

  # Run the two possible linearizations on values. In the process backend
  # submit both requests from the owner before observing either reply.
  defp compete({:immutable, _} = s, first, second) do
    {a, s} = L.step(s, {:authorization, first})
    {b, s} = L.step(s, {:authorization, second})
    {a, b, s}
  end

  defp compete({:process, pid} = s, first, second) do
    a = :gen_server.send_request(pid, {:authorization, first})
    b = :gen_server.send_request(pid, {:authorization, second})
    assert {:reply, x} = :gen_server.receive_response(a, 1000)
    assert {:reply, y} = :gen_server.receive_response(b, 1000)
    {x, y, s}
  end

  for backend <- [:immutable, :process] do
    describe Atom.to_string(backend) do
      setup do
        initial = L.open(unquote(backend))
        on_exit(fn -> L.close(initial) end)
        {{:ok, id}, s} = L.step(initial, {:plan, :issue, nil})
        {:pending, s} = L.step(s, {:commit, id})
        {:installed, s} = L.step(s, {:activate, id})
        {{:collected, marker}, s} = L.step(s, {:collect, id})

        identity = %{
          principal: make_ref(),
          scope: make_ref(),
          audience: make_ref(),
          recipient: make_ref(),
          record: make_ref()
        }

        %{
          s: step(s, {:bind, identity}, :bound),
          identity: identity,
          c: caller(identity),
          marker: marker
        }
      end

      test "renewal B intervenes before the first observation of A", %{
        s: s,
        identity: identity,
        c: c,
        marker: marker
      } do
        s = step(s, {:time, 10}, :ok)
        {s, a, tag} = renew(s, c, marker)
        s = step(s, {:time, 20}, :ok)
        {s, b, _} = renew(s, caller(identity), marker)
        first = receipt(s, a, :renew)
        second = receipt(s, b, :renew)

        assert %{binding: ^c, operation: ^a, last_seen: 10, phase: :renew, result: :renewed} =
                 first

        assert first.domain == stats(s).domain
        assert first.generation == second.generation
        assert first.family == second.family
        assert first.version != second.version
        assert second.version == stats(s).version
        assert second.last_seen == 20
        s = step(s, {:returned, a, c, {:ok, :unit}}, :observed)
        s = step(s, {:drained, a, tag, :ok}, :denied)
        s = step(s, {:consume, a, c, :ok}, :denied)
        assert first == receipt(s, a, :renew)
        assert %{effects: 0, writes: 4, status: :active} = stats(s)
      end

      test "two serialized contenders yield one increment and one stable receipt", %{
        s: s,
        c: c,
        marker: marker
      } do
        {s, id} = ready(s, c, marker)
        attempt = {:consume, id, c, :ok}
        {:applied, :denied, s} = compete(s, attempt, attempt)
        first = receipt(s, id, :effect)
        assert %{phase: :effect, result: :applied, operation: ^id, binding: ^c} = first
        s = step(s, attempt, :denied)
        assert first == receipt(s, id, :effect)
        assert %{effects: 1, writes: 3} = stats(s)
      end

      for first <- [:cancel, :consume] do
        @tag first: first
        test "#{first} wins the race between cancellation and use", %{
          s: s,
          c: c,
          marker: marker,
          first: first
        } do
          {s, id} = ready(s, c, marker)
          cancel = {:cancel, id}
          use_once = {:consume, id, c, :ok}

          case first do
            :cancel ->
              {:cancelled, :denied, s} = compete(s, cancel, use_once)
              assert stats(s).effects == 0
              assert receipt(s, id, :effect) == nil

            :consume ->
              {:applied, :denied, s} = compete(s, use_once, cancel)
              assert stats(s).effects == 1
              assert receipt(s, id, :effect).result == :applied
          end
        end
      end

      test "revocation between commit and decision preserves only the receipt", %{
        s: s,
        c: c,
        marker: marker
      } do
        {s, id, tag} = renew(s, c, marker)
        before = receipt(s, id, :renew)
        s = step(s, :revoke, :invalidated)
        s = step(s, {:returned, id, c, {:ok, :unit}}, :observed)
        s = step(s, {:drained, id, tag, :ok}, :denied)
        s = step(s, {:consume, id, c, :ok}, :denied)
        assert before == receipt(s, id, :renew)
        assert stats(s).effects == 0
      end

      for loss <- [:caller, :cancel] do
        @tag loss: loss
        test "#{loss} during quarantine also fences a separately planned renewal", %{
          loss: loss,
          s: s,
          c: c,
          identity: identity,
          marker: marker
        } do
          {s, a} = ready(s, c, marker)
          other = caller(identity)
          {s, b, _} = grant(s, other, marker)
          domain = stats(s).domain
          s = step(s, {:consume, a, c, :lost_after}, :unknown)

          s =
            if loss == :caller,
              do: step(s, {:down, other.caller}, :ok),
              else: step(s, {:cancel, b}, :cancelled)

          s = step(s, {:lookup, domain, a, :effect}, :applied)
          s = step(s, {:renew, b, other, :ok}, :denied)
          assert %{effects: 1, writes: 3} = stats(s)
        end
      end

      test "caller loss before drain prevents readiness", %{s: s, c: c, marker: marker} do
        {s, id, tag} = renew(s, c, marker)
        s = step(s, {:returned, id, c, {:ok, :unit}}, :observed)
        s = step(s, {:down, c.caller}, :ok)
        s = step(s, {:drained, id, tag, :ok}, :denied)
        s = step(s, {:consume, id, c, :ok}, :denied)
        assert stats(s).effects == 0
      end

      test "unavailable preparation or effect cannot be retried", %{
        s: s,
        c: c,
        identity: identity,
        marker: marker
      } do
        {s, a, _} = grant(s, c, marker)
        s = step(s, {:renew, a, c, :unavailable}, :unavailable)
        s = step(s, {:renew, a, c, :ok}, :denied)
        assert stats(s).writes == 2
        other = caller(identity)
        {s, b} = ready(s, other, marker)
        s = step(s, {:consume, b, other, :unavailable}, :unavailable)
        s = step(s, {:consume, b, other, :ok}, :denied)
        assert %{effects: 0, writes: 3} = stats(s)
      end

      test "an installed but uncollected record cannot renew", %{identity: identity, c: c} do
        raw = L.open(unquote(backend))

        try do
          {{:ok, id}, s} = L.step(raw, {:plan, :issue, nil})
          {:pending, s} = L.step(s, {:commit, id})
          {:installed, s} = L.step(s, {:activate, id})
          assert {:denied, _} = L.step(s, {:authorization, {:bind, identity}})
          {{:collected, marker}, s} = L.step(s, {:collect, id})
          s = step(s, {:bind, identity}, :bound)
          {s, _} = ready(s, c, marker)
          assert stats(s).writes == 3
        after
          L.close(raw)
        end
      end

      test "an expired session cannot authorize on idle equality", %{s: s, c: c, marker: marker} do
        {s, id} = ready(s, c, marker)
        s = step(s, {:time, 2000}, :ok)
        s = step(s, {:consume, id, c, :ok}, :denied)
        assert %{status: :empty, effects: 0} = stats(s)
      end

      test "clock loss closes a domain with pending authority", %{s: s, c: c, marker: marker} do
        {s, id} = ready(s, c, marker)
        s = step(s, {:time, :unavailable}, :unavailable)
        s = step(s, {:consume, id, c, :ok}, :closed)
        assert stats(s).effects == 0
      end

      for field <- [:principal, :scope, :audience, :record, :caller, :runner, :recipient] do
        test "mismatched #{field} terminates the attempt even after restoration", %{
          s: s,
          c: c,
          marker: marker
        } do
          {s, id} = ready(s, c, marker)
          changed = Map.replace!(c, unquote(field), make_ref())
          s = step(s, {:consume, id, changed, :ok}, :denied)
          s = step(s, {:consume, id, c, :ok}, :denied)
          assert stats(s).effects == 0
        end
      end

      test "wrong result cancels and cannot be corrected", %{s: s, c: c, marker: marker} do
        {s, id, tag} = renew(s, c, marker)
        s = step(s, {:returned, id, c, {:error, :Rejected}}, :denied)
        s = step(s, {:returned, id, c, {:ok, :unit}}, :denied)
        s = step(s, {:drained, id, tag, :ok}, :denied)
        assert stats(s).effects == 0
      end

      for fault <- [:early, :missing, :wrong, :failed, :late] do
        @tag fault: fault
        test "#{fault} drain cannot authorize or be retried", %{
          s: s,
          c: c,
          marker: marker,
          fault: fault
        } do
          {s, id, tag} = renew(s, c, marker)

          s =
            if fault == :early, do: s, else: step(s, {:returned, id, c, {:ok, :unit}}, :observed)

          s = if fault == :late, do: step(s, {:time, 1000}, :ok), else: s

          event =
            case fault do
              :missing -> {:consume, id, c, :ok}
              :wrong -> {:drained, id, make_ref(), :ok}
              :failed -> {:drained, id, tag, :failed}
              _ -> {:drained, id, tag, :ok}
            end

          s = step(s, event, :denied)
          s = step(s, {:drained, id, tag, :ok}, :denied)
          s = step(s, {:consume, id, c, :ok}, :denied)
          assert stats(s).effects == 0
        end
      end

      for loss <- [:caller, :runner, :revoke, :cancel, :deadline, :superseded, :rotation] do
        @tag loss: loss
        test "#{loss} after a positive decision prevents use", %{
          loss: loss,
          s: s,
          c: c,
          marker: marker,
          identity: identity
        } do
          s = step(s, {:time, 100}, :ok)
          {s, id, tag} = grant(s, c, marker)
          s = step(s, {:time, 500}, :ok)
          s = step(s, {:renew, id, c, :ok}, :renewed)
          s = step(s, {:returned, id, c, {:ok, :unit}}, :observed)
          s = step(s, {:drained, id, tag, :ok}, :ready)
          before = receipt(s, id, :renew)

          s =
            case loss do
              :caller -> step(s, {:down, c.caller}, :ok)
              :runner -> step(s, {:down, c.runner}, :ok)
              :revoke -> step(s, :revoke, :invalidated)
              :cancel -> step(s, {:cancel, id}, :cancelled)
              :deadline -> step(s, {:time, 2100}, :ok)
              :superseded -> elem(renew(s, caller(identity), marker), 0)
              :rotation -> step(s, {:rotate, marker}, :pending)
            end

          s = step(s, {:consume, id, c, :ok}, :denied)
          assert receipt(s, id, :renew) == before
          assert stats(s).effects == 0
        end
      end

      test "missing presentation or a changed binding cannot renew", %{s: s, c: c, marker: marker} do
        assert {:denied, _} =
                 L.step(s, {:authorization, {:grant, %{c | scope: make_ref()}, marker}})

        {s, id, _} = grant(s, c, make_ref())
        s = step(s, {:renew, id, c, :ok}, :denied)
        {s, id, _} = grant(s, caller(Map.drop(c, [:runner, :caller])), marker)
        s = step(s, {:renew, id, c, :ok}, :denied)
        assert %{writes: 2, effects: 0} = stats(s)
      end

      test "regressing clock closes outstanding work", %{s: s, c: c, marker: marker} do
        s = step(s, {:time, 70}, :ok)
        {s, id} = ready(s, c, marker)
        s = step(s, {:time, 69}, :unavailable)
        s = step(s, {:consume, id, c, :ok}, :closed)
        assert stats(s).effects == 0
      end

      for phase <- [:renew, :effect], loss <- [:lost_before, :lost_after] do
        @tag phase: phase, loss: loss
        test "#{phase} #{loss} quarantines, reconciles by exact key and never replays", %{
          phase: phase,
          loss: loss,
          s: s,
          c: c,
          marker: marker
        } do
          {s, id, event, tag} =
            case phase do
              :renew ->
                {s, id, tag} = grant(s, c, marker)
                {s, id, {:renew, id, c, loss}, tag}

              :effect ->
                {s, id} = ready(s, c, marker)
                {s, id, {:consume, id, c, loss}, nil}
            end

          domain = stats(s).domain
          s = step(s, event, :unknown)
          s = step(s, {:consume, id, c, :ok}, :quarantined)
          s = step(s, {:lookup, make_ref(), id, phase}, :denied)
          s = step(s, {:lookup, domain, make_ref(), phase}, :denied)
          other = if phase == :renew, do: :effect, else: :renew
          s = step(s, {:lookup, domain, id, other}, :denied)
          s = step(s, event, :quarantined)

          s =
            if loss == :lost_after do
              expected = if phase == :renew, do: :renewed, else: :applied
              s = step(s, {:lookup, domain, id, phase}, expected)
              s = step(s, {:returned, id, c, {:ok, :unit}}, :denied)
              s = step(s, {:drained, id, tag, :ok}, :denied)
              step(s, {:consume, id, c, :ok}, :denied)
            else
              s = step(s, {:lookup, domain, id, phase}, :unknown)
              step(s, event, :closed)
            end

          assert stats(s).effects == if(phase == :effect and loss == :lost_after, do: 1, else: 0)
          assert stats(s).writes == if(phase == :renew and loss == :lost_before, do: 2, else: 3)
        end
      end

      test "unavailable reconciliation discards authority without reversing an effect", %{
        s: s,
        c: c,
        marker: marker
      } do
        {s, id} = ready(s, c, marker)
        s = step(s, {:consume, id, c, :lost_after}, :unknown)
        s = step(s, {:lookup, stats(s).domain, id, :effect, :unavailable}, :unknown)
        s = step(s, {:consume, id, c, :ok}, :closed)
        assert stats(s).effects == 1
      end

      test "restart cannot consume a prior operation", %{
        s: s,
        c: c,
        marker: marker,
        identity: identity
      } do
        {_, id} = ready(s, c, marker)
        fresh = L.open(unquote(backend))

        try do
          {{:ok, issue}, next} = L.step(fresh, {:plan, :issue, nil})
          {:pending, next} = L.step(next, {:commit, issue})
          {:installed, next} = L.step(next, {:activate, issue})
          {{:collected, _}, next} = L.step(next, {:collect, issue})
          next = step(next, {:bind, identity}, :bound)
          assert stats(next).domain != stats(s).domain
          next = step(next, {:consume, id, c, :ok}, :denied)
          assert stats(next).effects == 0
        after
          L.close(fresh)
        end
      end
    end
  end
end
