Application.load(:ternlo)
hosts = __DIR__
[root, json, mode] = System.argv()
Code.require_file("provider_check.exs", hosts)
Code.require_file("provider_loader.exs", hosts)

if mode == "collision" do
  defmodule :member do
  end
end

# A pending module passes both freshness checks, but OTP refuses the batch.
pending =
  if mode == "pending" do
    Process.register(self(), :inert_fixture_owner)

    task =
      Task.async(fn ->
        defmodule :member do
          @on_load :wait
          def wait do
            send(:inert_fixture_owner, {:pending, self()})

            receive do
              :release -> :ok
            after
              15_000 -> :error
            end
          end
        end
      end)

    receive do
      {:pending, pid} ->
        true = Ternlo.ProviderLoader.fresh?()
        # Count calls only in this isolated VM. Never capture arguments.
        session = :trace.session_create(:inert_load, self(), [])

        for mfa <- [
              {:code, :atomic_load, 1},
              {Ternlo.ProviderLoader, :owner, 0},
              {Ternlo.ProviderLoader, :runner, 2}
            ] do
          1 = :trace.function(session, mfa, true, [:call_count])
        end

        {task, pid, session}
    after
      5000 -> exit(:pending_timeout)
    end
  end

pins = JSON.decode!(json)

result =
  if mode == "check_only",
    do: Ternlo.ProviderCheck.verify(root),
    else: Ternlo.ProviderLoader.run_inert(root, Map.delete(pins, "operator"))

result =
  if mode == "reuse" and result == :inert_verified do
    g = make_ref()
    Process.put(:ternlo_inert_slot, {g, System.monotonic_time(:millisecond) + 2000})
    {:ok, :unit} = apply(:app, :run, [g])
    {:error, :Rejected} = apply(:app, :run, [g])
    %{calls: 2, receipt: :invalid} = Process.get(:ternlo_inert_receipt)
    :rejected = Ternlo.ProviderLoader.run_inert(root, pins)
    :single_use
  else
    result
  end

# Observe the module table before allowing the synthetic member to finish.
loaded = for m <- [:app, :member, :"std.provider"], :code.is_loaded(m) != false, do: m

result =
  if pending do
    {task, pid, session} = pending

    try do
      true = Process.alive?(pid)
      {:call_count, 1} = :trace.info(session, {:code, :atomic_load, 1}, :call_count)
      {:call_count, 0} = :trace.info(session, {Ternlo.ProviderLoader, :owner, 0}, :call_count)
      {:call_count, 0} = :trace.info(session, {Ternlo.ProviderLoader, :runner, 2}, :call_count)
      false = :code.is_loaded(Ternlo.OTPBroker)
      false = :code.is_loaded(Ternlo.OTPProvider)
      {result, :atomic_attempted, :no_execution}
    after
      :trace.session_destroy(session)
      send(pid, :release)
      {:module, :member, _, _} = Task.await(task)
    end
  else
    result
  end

IO.inspect({result, loaded}, limit: :infinity)
