defmodule Ternlo.ProviderLoader do
  @moduledoc "Fixed synthetic profiles for a disposable VM."
  alias Ternlo.Registry
  @lifecycle [:issue, :verify, :rotate, :logout]
  @grant %{
    run: "VerifyGrant",
    verify: "VerifyGrant",
    issue: "IssueGrant",
    rotate: "RotateGrant",
    logout: "LogoutGrant"
  }
  @adapter :"std.provider"
  @targets [:app, :member, @adapter]
  @metadata [{:module_info, 0}, {:module_info, 1}]
  @info [{:erlang, :get_module_info, 1}, {:erlang, :get_module_info, 2}]

  def fresh? do
    not Node.alive?() and Enum.all?(@targets, &(:code.which(&1) == :non_existing))
  end

  defp files(paths) do
    Enum.map(paths, fn path -> {Path.basename(path), Registry.hash(File.read!(path))} end)
    |> :erlang.term_to_binary()
    |> Registry.hash()
  end

  def identity(profile \\ :inert) do
    escript = System.find_executable("escript")

    bin = Path.join([to_string(:code.root_dir()), "erts-#{:erlang.system_info(:version)}", "bin"])

    runtime =
      {System.otp_release(), :erlang.system_info(:version),
       :erlang.system_info(:system_architecture), :compile.module_info(:md5), System.version()}

    common = %{
      "compiler" => files(Path.wildcard(Application.app_dir(:ternlo, "ebin/*.beam"))),
      "emulator" => files(Enum.map(~w(beam.smp erlexec), &Path.join(bin, &1))),
      "runtime" => Registry.hash(:erlang.term_to_binary(runtime)),
      "worker" => files([Application.app_dir(:ternlo, "priv/compile.escript")]),
      "escript" => Registry.hash([escript, File.read!(escript)]),
      "adapter" => Registry.hash(adapter(profile))
    }

    case profile do
      :inert ->
        Map.merge(common, %{
          "profile" => "ternlo-inert-1",
          "bootstrap" => host_files(~w(provider_loader.exs provider_check.exs inert_vm.exs))
        })

      {:live_lifecycle, store} when store in [:immutable, :process] ->
        Map.merge(common, %{
          "profile" => "ternlo-lifecycle-otp-#{store}-1",
          "bootstrap" =>
            host_files(~w(provider_loader.exs provider_check.exs live_lifecycle_vm.exs)),
          "broker" =>
            host_files(~w(live_lifecycle.exs lifecycle.exs offline_receipt.exs otp_provider.exs))
        })

      {:lifecycle, store} when store in [:immutable, :process] ->
        Map.merge(common, %{
          "profile" => "ternlo-lifecycle-model-#{store}-1",
          "bootstrap" =>
            host_files(
              ~w(provider_loader.exs provider_check.exs lifecycle_vm.exs checked_lifecycle.exs)
            ),
          "model" => host_files(~w(lifecycle.exs offline_receipt.exs))
        })

      :live_handoff ->
        Map.merge(common, %{
          "profile" => "ternlo-handoff-otp-1",
          "bootstrap" =>
            host_files(
              ~w(provider_loader.exs provider_check.exs live_handoff_vm.exs live_handoff.exs)
            ),
          "broker" => host_files(~w(handoff_broker.exs cross_request.exs otp_provider.exs))
        })

      :handoff ->
        Map.merge(common, %{
          "profile" => "ternlo-handoff-model-1",
          "bootstrap" =>
            host_files(
              ~w(provider_loader.exs provider_check.exs handoff_vm.exs checked_handoff.exs)
            ),
          "model" => host_files(~w(cross_request.exs))
        })

      :otp ->
        Map.merge(common, %{
          "profile" => "ternlo-otp-1",
          "bootstrap" =>
            host_files(~w(provider_loader.exs provider_check.exs otp_vm.exs checked_otp.exs)),
          "broker" => host_files(~w(otp_broker.exs otp_domain.exs otp_provider.exs))
        })
    end
  end

  defp host_files(names), do: files(Enum.map(names, &Path.join(__DIR__, &1)))

  defp adapter(profile) do
    file =
      case profile do
        {:live_lifecycle, _} -> "live_lifecycle_provider.erl"
        {:lifecycle, _} -> "lifecycle_provider.erl"
        :inert -> "inert_provider.erl"
        :otp -> "checked_provider.erl"
        :handoff -> "handoff_provider.erl"
        :live_handoff -> "live_handoff_provider.erl"
      end

    path = Path.join(__DIR__, file) |> String.to_charlist()

    {:ok, @adapter, beam} =
      :compile.noenv_file(path, [:binary, :deterministic, :no_error_module_mismatch])

    beam
  end

  defp edges(:inert),
    do: [
      {:erlang, :+, 2},
      {:erlang, :get, 1},
      {:erlang, :erase, 1},
      {:erlang, :put, 2},
      {:erlang, :monotonic_time, 1}
    ]

  defp edges(:live_handoff),
    do: [{Ternlo.LiveHandoff, :issue, 1}, {Ternlo.LiveHandoff, :verify, 1}]

  defp edges(:handoff),
    do: [{Ternlo.CheckedHandoff, :issue, 1}, {Ternlo.CheckedHandoff, :verify, 1}]

  defp edges({:live_lifecycle, _}), do: Enum.map(@lifecycle, &{Ternlo.LiveLifecycle, &1, 1})
  defp edges({:lifecycle, _}), do: Enum.map(@lifecycle, &{Ternlo.CheckedLifecycle, &1, 1})

  defp edges(:otp), do: [{Ternlo.CheckedOTP, :verify, 1}]

  def validate(entries, artifacts, pins, profile \\ :inert)

  def validate([app, member], [a, m], pins, profile) do
    actions =
      case profile do
        {kind, _} when kind in [:lifecycle, :live_lifecycle] -> @lifecycle
        p when p in [:handoff, :live_handoff] -> [:issue, :verify]
        _ -> [:verify]
      end

    root = if actions == [:verify], do: [:run], else: actions
    adapter = adapter(profile)

    with true <- Registry.hash(adapter) == pins["adapter"],
         true <- surface?(adapter, @adapter, actions, edges(profile)),
         true <- compiled?(app, a, :app, root, :member),
         true <- compiled?(member, m, :member, actions, @adapter) do
      {:ok,
       [
         {:app, ~c"checked-app", a.beam},
         {:member, ~c"checked-member", m.beam},
         {@adapter, ~c"checked-provider", adapter}
       ]}
    else
      _ -> :rejected
    end
  end

  def validate(_, _, _, _), do: :rejected

  def compiled?(entry, a, mod, fun, dep) when is_atom(fun),
    do: compiled?(entry, a, mod, [fun], dep)

  def compiled?(entry, a, mod, functions, dep) do
    edges = for f <- functions, do: {dep, if(f == :run, do: :verify, else: f), 1}

    exports =
      for fun <- functions do
        %{
          name: Atom.to_string(fun),
          pure: false,
          optional: [],
          sendable: [],
          parameters: [
            %{name: "g", type: Map.fetch!(@grant, fun)}
          ],
          returns: "Result<Unit, ProviderError>"
        }
      end

    m = a.manifest

    a.name == Atom.to_string(mod) and m.module == a.name and m.format == 1 and
      m.exports == exports and m.types == [] and m.tests == [] and
      Registry.hash(entry.source) == m.source_sha256 and Registry.hash(a.beam) == m.beam_sha256 and
      surface?(a.beam, mod, functions, edges)
  rescue
    KeyError -> false
  end

  defp surface?(beam, mod, functions, edges) do
    case :beam_lib.chunks(beam, [:exports, :imports]) do
      {:ok, {^mod, [exports: exports, imports: imports]}} ->
        Enum.sort(exports) == Enum.sort(Enum.map(functions, &{&1, 1}) ++ @metadata) and
          Enum.sort(imports) == Enum.sort(edges ++ @info) and
          forwarders?(beam, mod, functions, edges)

      _ ->
        false
    end
  end

  # Two operations share the same import set even when their targets are
  # reversed. On the pinned toolchain each must be a direct tail call.
  defp forwarders?(_, _, [_], _), do: true

  defp forwarders?(beam, mod, functions, edges)
       when functions in [[:issue, :verify], @lifecycle] do
    case :beam_disasm.file(beam) do
      {:beam_file, ^mod, _, _, _, code} ->
        Enum.all?(edges, fn {dep, action, 1} ->
          case List.keyfind(code, action, 1) do
            {:function, ^action, 1, _, instructions} ->
              Enum.reject(instructions, &metadata?/1) ==
                [{:call_ext_only, 1, {:extfunc, dep, action, 1}}]

            _ ->
              false
          end
        end)

      _ ->
        false
    end
  end

  defp metadata?({:line, _}), do: true
  defp metadata?({:label, _}), do: true
  defp metadata?({:func_info, _, _, _}), do: true
  defp metadata?(_), do: false

  def accept(
        %{outcome: {:ok, :unit}, observed: {:ok, :unit}, calls: 1, receipt: :observed},
        now,
        until
      )
      when now < until, do: :confirmed

  def accept(_, _, _), do: :rejected
  def finish(:confirmed, [:setup, :verification, :stopped]), do: :inert_verified
  def finish(_, _), do: :rejected

  defp now, do: System.monotonic_time(:millisecond)

  # The launcher monitors the owner independently of any call it waits on.
  def run_inert(root, pins) do
    with :loaded <- Ternlo.ProviderCheck.load_inert(root, pins) do
      {owner, ref} = spawn_monitor(fn -> exit(owner()) end)
      watch(owner, ref, 5000)
    end
  end

  def watch(owner, ref, timeout) do
    receive do
      {:DOWN, ^ref, :process, ^owner, :inert_verified} -> :inert_verified
      {:DOWN, ^ref, :process, ^owner, _} -> :rejected
    after
      timeout ->
        Process.exit(owner, :kill)

        receive do
          {:DOWN, ^ref, :process, ^owner, _} -> :rejected
        after
          1000 -> :rejected
        end
    end
  end

  defp owner do
    Process.flag(:trap_exit, true)
    owner = self()
    tag = make_ref()
    {runner, ref} = :erlang.spawn_opt(fn -> runner(owner, tag) end, [:link, :monitor])

    setup =
      receive do
        {^tag, :setup} -> :setup
        {:DOWN, ^ref, :process, ^runner, _} -> exit(:rejected)
      end

    until = now() + 2000
    send(runner, {tag, until})

    {decision, phase} =
      receive do
        {^tag, :verification, evidence} -> {accept(evidence, now(), until), :verification}
        {:DOWN, ^ref, :process, ^runner, _} -> exit(:rejected)
      after
        max(until - now(), 0) -> exit(:rejected)
      end

    receive do
      {:DOWN, ^ref, :process, ^runner, :normal} ->
        finish(decision, [setup, phase, :stopped])

      {:DOWN, ^ref, :process, ^runner, _} ->
        :rejected
    end
  end

  defp runner(owner, tag) do
    send(owner, {tag, :setup})

    receive do
      {^tag, until} ->
        true = now() < until
        g = make_ref()
        Process.put(:ternlo_inert_slot, {g, until})
        outcome = apply(:app, :run, [g])
        %{argument: ^g} = observation = Process.delete(:ternlo_inert_receipt)
        nil = Process.delete(:ternlo_inert_slot)
        evidence = observation |> Map.delete(:argument) |> Map.put(:outcome, outcome)
        send(owner, {tag, :verification, evidence})
    end
  catch
    _, _ -> exit(:rejected)
  end
end
