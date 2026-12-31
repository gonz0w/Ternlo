defmodule Ternlo.ProviderCheck do
  @moduledoc "Closed, offline verification fixture. No executable entries leave this module."
  alias Ternlo.{Checker, Ecosystem, Registry}
  alias Ternlo.Checker.Imports
  import Ternlo.Registry, only: [fail: 1]

  @caps ["provider_verify"]
  @member %{
    "name" => "member",
    "version" => "1.0.0",
    "dependencies" => %{},
    "capabilities" => @caps
  }
  @root Map.merge(@member, %{
          "name" => "app",
          "dependencies" => %{"member" => "1.0.0"},
          "workspace" => ["member"],
          "allow" => %{"member" => @caps}
        })
  @signature "(g: VerifyGrant) -> Result<Unit, ProviderError>"
  @result {"Result", ["Unit", "ProviderError"]}

  def resolve(root) do
    {bytes, _} = snapshot(root)
    Registry.replace(Path.join(root, "ternlo.lock"), bytes)
    Registry.hash(bytes)
  end

  def resolve_handoff(root), do: resolve_profile(root, :handoff)
  def resolve_lifecycle(root), do: resolve_profile(root, :lifecycle)

  defp resolve_profile(root, profile) do
    {bytes, _} = snapshot(root, profile)
    Registry.replace(Path.join(root, "ternlo.lock"), bytes)
    Registry.hash(bytes)
  end

  def verify(root) do
    {expected, _} = snapshot(root)
    bytes = Registry.read(Path.join(root, "ternlo.lock"))
    Ecosystem.check_lock!(root, bytes, expected, :offline)
  end

  # The separate host is absent when running the check-only script.
  @compile {:no_warn_undefined, Ternlo.ProviderLoader}
  def load_inert(root, pins), do: load(root, pins, :inert)
  def load_otp(root, pins), do: load(root, pins, :otp)

  def load_handoff(root, pins), do: load(root, pins, :handoff)

  def load_live_handoff(root, pins), do: load(root, pins, :live_handoff)

  def load_live_lifecycle(root, pins, store) when store in [:immutable, :process],
    do: load(root, pins, {:live_lifecycle, store})

  def load_lifecycle(root, pins, store) when store in [:immutable, :process],
    do: load(root, pins, {:lifecycle, store})

  defp load(root, pins, profile) do
    alias Ternlo.ProviderLoader

    with true <- ProviderLoader.fresh?(),
         {expected, entries} <- snapshot(root, profile),
         :ok <-
           Ecosystem.check_lock!(
             root,
             Registry.read(Path.join(root, "ternlo.lock")),
             expected,
             :offline
           ),
         true <-
           Map.put(ProviderLoader.identity(profile), "lock", Registry.hash(expected)) == pins,
         {:ok, artifacts} <- Ternlo.Project.compile(entries),
         {:ok, binaries} <- ProviderLoader.validate(entries, artifacts, pins, profile),
         true <- ProviderLoader.fresh?(),
         :ok <- :code.atomic_load(binaries) do
      :loaded
    else
      _ -> :rejected
    end
  rescue
    _ -> :rejected
  end

  # Read the closed graph directly. Never enter the registry solver, Project cache
  # or execution during resolution and ordinary verification.
  defp snapshot(root), do: snapshot(root, :verify)

  defp snapshot(root, :live_handoff), do: snapshot(root, :handoff)

  defp snapshot(root, {:live_lifecycle, _}), do: snapshot(root, :lifecycle)
  defp snapshot(root, {:lifecycle, _}), do: snapshot(root, :lifecycle)

  defp snapshot(root, profile) do
    caps =
      case profile do
        :lifecycle -> ~w(provider_issue provider_verify provider_rotate provider_logout)
        :handoff -> ["provider_issue" | @caps]
        _ -> @caps
      end

    manifest = %{@root | "capabilities" => caps, "allow" => %{"member" => caps}}
    app = package(root, manifest, "root", "member")
    packages = directory(root, "packages", ["member"])

    member =
      package(
        Path.join(packages, "member"),
        %{@member | "capabilities" => caps},
        "workspace",
        "std.provider"
      )

    api = provider(profile)
    checked = check(member.source, "member", "verify", "std.provider", api, profile)

    entry =
      check(
        app.source,
        "app",
        "run",
        "member",
        Map.put(api, "member", Imports.interface(checked)),
        profile
      )

    lock =
      Ecosystem.lock_data(manifest, %{"app" => app, "member" => member}, %{}) |> Registry.encode()

    {lock,
     [
       %{checked: entry, source: app.source, path: "app.ternlo"},
       %{checked: checked, source: member.source, path: "member.ternlo"}
     ]}
  end

  defp directory(root, name, files) do
    path = Registry.directory(Path.join(root, name))
    unless Enum.sort(File.ls!(path)) == files, do: fail("workspace policy")
    path
  end

  defp package(dir, manifest, origin, dependency) do
    Registry.directory(dir)

    allowed =
      if origin == "root",
        do: ~w(ternlo.json src packages ternlo.lock ternlo.approved),
        else: ~w(ternlo.json src)

    unless File.ls!(dir) -- allowed == [], do: fail("workspace policy")
    actual = Path.join(dir, "ternlo.json") |> Registry.read() |> Registry.decode()
    unless actual == manifest, do: fail("workspace policy")
    source = directory(dir, "src", ["main.ternlo"]) |> Path.join("main.ternlo") |> Registry.read()
    body = %{"manifest" => actual, "files" => %{"main.ternlo" => source}}

    %{
      m: actual,
      origin: origin,
      sha: Registry.hash(Registry.encode(body)),
      modules: [actual["name"]],
      imports: [dependency],
      source: source
    }
  end

  # Import only declaration nodes. The provider has no body, implementation,
  # or globally registered types. Both paths use normal imported-call effects.
  defp actions(:handoff), do: [{"issue", "IssueGrant"}, {"verify", "VerifyGrant"}]

  defp actions(:lifecycle),
    do: actions(:handoff) ++ [{"rotate", "RotateGrant"}, {"logout", "LogoutGrant"}]

  defp actions(_), do: [{"verify", "VerifyGrant"}]

  defp provider(profile) do
    extra =
      for {name, type} <- actions(profile), name != "verify", into: "" do
        """
        pub opaque type #{type} { Hidden#{String.capitalize(name)} }
        pub fn #{name}(g: #{type}) -> Result<Unit, ProviderError> { () }
        """
      end

    tree =
      parse("""
      module spec
      pub opaque type VerifyGrant { Hidden }
      pub type ProviderError { Rejected, Unavailable, UnknownOutcome }
      pub fn verify#{@signature} { () }
      #{extra}
      """)

    items =
      Enum.map(tree.fields.items, fn
        %{kind: :function} = fun ->
          name = "std.provider." <> fun.fields.name.text
          fun = put_in(fun.fields.name.text, name)
          put_in(fun.fields.body, nil)

        %{fields: %{name: %{text: "ProviderError"}}} = error ->
          error

        grant ->
          %{
            grant
            | kind: :opaque,
              fields: Map.take(grant.fields, [:name, :public, :attributes, :params])
          }
      end)

    %{"std.provider" => items}
  end

  defp check(source, mod, _, dependency, api, profile) when profile in [:handoff, :lifecycle] do
    call = if dependency == "std.provider", do: "provider", else: "member"

    declarations =
      for {name, type} <- actions(profile), into: "" do
        "pub fn #{name}(g: #{type}) -> Result<Unit, ProviderError> { #{call}.#{name}(g) }\n"
      end

    expected = "module #{mod}\nimport #{dependency}\n" <> declarations

    unless source == expected, do: fail("unexpected handoff declaration")

    case Checker.check(parse(source), source, api) do
      {:error, [d | _]} ->
        fail(d.code)

      {:ok, checked} ->
        for {action, type} <- actions(profile),
            key <- [action, dependency <> "." <> action] do
          signature = %{args: [type], result: @result, pure: false}

          unless Map.take(checked.functions[key], Map.keys(signature)) == signature,
            do: fail("invalid signature")
        end

        checked
    end
  end

  defp check(source, mod, name, dependency, api, _) do
    tree = parse(source)
    expected = parse("module #{mod}\nimport #{dependency}\npub fn #{name}#{@signature} { () }")
    unless declaration(tree) == declaration(expected), do: fail("unexpected declaration")

    case Checker.check(tree, source, api) do
      {:error, [d | _]} ->
        fail(d.code)

      {:ok, checked} ->
        target = dependency <> ".verify"
        signature = %{args: ["VerifyGrant"], result: @result, pure: false}

        for key <- [name, target] do
          unless Map.take(checked.functions[key], Map.keys(signature)) == signature,
            do: fail("invalid signature")
        end

        [fun] = checked.tree.fields.items

        case fun.fields.body.fields.items do
          [
            %{
              kind: :call,
              fields: %{
                target: %{kind: :reference, fields: %{token: %{text: ^target}}},
                args: [%{kind: :reference, fields: %{token: %{text: "g"}}}]
              }
            }
          ] ->
            checked

          _ ->
            fail("expected direct call")
        end
    end
  end

  defp parse(source) do
    case Ternlo.parse(source) do
      {:ok, t} -> t
      _ -> fail("invalid declaration")
    end
  end

  # Compare the parsed header before Imports.resolve removes alias information.
  # Leave purity and body checking to the ordinary semantic pass.
  defp declaration(%{fields: %{items: [import_node, %{kind: :function} = fun], name: name}}) do
    shape([name, import_node, Map.drop(fun.fields, [:body, :pure])])
  end

  defp declaration(_), do: fail("unexpected declaration")
  defp shape(%Ternlo.Token{kind: k, text: t}), do: {k, t}
  defp shape(%Ternlo.Node{kind: k, fields: f}), do: {k, shape(f)}
  defp shape(m) when is_map(m), do: Map.new(m, fn {k, v} -> {k, shape(v)} end)
  defp shape(l) when is_list(l), do: Enum.map(l, &shape/1)
  defp shape(v), do: v
end
