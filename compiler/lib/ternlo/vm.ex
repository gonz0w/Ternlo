defmodule Ternlo.VM do
  @moduledoc "Launch a first-party program on a fresh OTP VM."
  # Only fixed Erlang code goes through -eval. Project names are data.
  @loader """
  {ok, Bytes} = file:read_file("input.etf"),
  {Modules, Input} = binary_to_term(Bytes, [safe]),
  Atom = fun(B) -> binary_to_atom(B, utf8) end,
  {module,ternlo_rt} = code:load_abs(filename:absname("ternlo_rt")),
  lists:foreach(fun({Name,Hash}) ->
    M = Atom(Name),
    non_existing = code:which(M),
    File = "beams/" ++ binary_to_list(Name) ++ ".beam",
    {ok, Beam} = file:read_file(File),
    Hash = binary:encode_hex(crypto:hash(sha256, Beam),lowercase),
    {module, M} = code:load_binary(M, File, Beam)
  end, Modules),
  """

  @main """
  {Name,Scopes,Path,Packages} = Input,
  logger:set_primary_config(level, emergency),
  Base = [S || S <- [supervisor,output], lists:member(atom_to_binary(S),Scopes)],
  Files = case Path of <<>> -> []; _ -> [{input,Path}] end,
  Allowed = case Packages of [] -> Base ++ Files; _ -> [{packages,Packages}|Base ++ Files] end,
  case ternlo_rt:run(Atom(Name),Allowed) of
    {ok,unit} -> halt(0);
    unit -> halt(0);
    {error,'Denied'} -> io:format("Grant denied~n"), halt(1);
    _ -> io:format("Application failed~n"), halt(1)
  end.
  """

  def run(artifacts, scopes, path \\ "", packages \\ []) do
    mains =
      for a <- artifacts, f <- a.ir.functions, f.public and f.name == "main", do: {a.name, f}

    case mains do
      [{name, %{params: [%{type: "Grants"}], result: t, optional: []}}]
      when t in ["Unit", {"Result", ["Unit", "CallError"]}] ->
        execute(artifacts, {name, scopes, path, packages}, @main)

      _ ->
        {"Expected one pub fn main(grants: Grants) -> Unit or Unit ! CallError", 1}
    end
  end

  def discovery_files, do: beams([:ternlo_discovery])
  def persistent_files, do: beams([:ternlo_persistent, :ternlo_discovery])
  def runtime_files, do: beams([:ternlo_rt, :ternlo_resource, :ternlo_worker])

  def web_files,
    do: beams([:ternlo_web, :ternlo_db, :ternlo_json, :ternlo_client, :ternlo_http, :ternlo_rt])

  def parallel_files, do: beams([:ternlo_parallel, :ternlo_mature])
  def mature_files, do: beams([:ternlo_mature])
  def cluster_files, do: beams([:ternlo_mesh, :ternlo_resource, :ternlo_rt])
  def decimal_files, do: beams([:ternlo_decimal])
  def service_files, do: beams([:ternlo_pg, :ternlo_remote, :ternlo_http, :ternlo_service])

  # Runtime artifacts are copied into application output, even when the
  # compiler modules themselves have already been loaded. This private VM
  # owns exactly one snapshot for its lifetime.
  @doc false
  def pin_runtime(modules) do
    runtime =
      for mod <- modules,
          not String.starts_with?(Atom.to_string(mod), "Elixir."),
          into: %{},
          do: {mod, File.read!(:code.which(mod))}

    :persistent_term.put({__MODULE__, :runtime}, runtime)
  end

  defp beams(modules) do
    snapshot = :persistent_term.get({__MODULE__, :runtime}, nil)

    for mod <- modules, into: %{} do
      bytes = if snapshot, do: Map.fetch!(snapshot, mod), else: File.read!(:code.which(mod))
      {"#{mod}.beam", bytes}
    end
  end

  def copy_runtime(dir) do
    for {name, bytes} <-
          runtime_files()
          |> Map.merge(persistent_files())
          |> Map.merge(cluster_files())
          |> Map.merge(parallel_files())
          |> Map.merge(decimal_files())
          |> Map.merge(web_files()),
        do: File.write!(Path.join(dir, name), bytes)
  end

  def execute(artifacts, input, runner, debug \\ nil) do
    dir =
      Path.join(
        System.tmp_dir!(),
        "ternlo-vm-" <> Base.url_encode64(:crypto.strong_rand_bytes(18))
      )

    File.mkdir!(dir)

    try do
      File.chmod!(dir, 0o700)
      copy_runtime(dir)
      beams = Path.join(dir, "beams")
      File.mkdir!(beams)
      for a <- artifacts, do: File.write!(Path.join(beams, a.name <> ".beam"), a.beam)

      File.write!(
        Path.join(dir, "input.etf"),
        :erlang.term_to_binary({Enum.map(artifacts, &{&1.name, &1.manifest.beam_sha256}), input})
      )

      env = for key <- ~w(ERL_AFLAGS ERL_FLAGS ERL_ZFLAGS ERL_LIBS ERL_PATH), do: {key, nil}

      if debug do
        File.cp!(:code.which(:ternlo_debug), Path.join(dir, "ternlo_debug.beam"))
        debug.(dir, env, @loader <> runner)
      else
        System.cmd(
          "erl",
          [
            "+S",
            "2:2",
            "-boot",
            "start_clean",
            "-noshell",
            "-noinput",
            "-eval",
            @loader <> runner
          ],
          env: env,
          cd: dir,
          stderr_to_stdout: true
        )
      end
    after
      File.rm_rf!(dir)
    end
  end
end
