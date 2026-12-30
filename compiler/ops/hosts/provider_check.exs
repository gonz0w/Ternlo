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

  def verify(root) do
    {expected, _} = snapshot(root)
    bytes = Registry.read(Path.join(root, "ternlo.lock"))
    Ecosystem.check_lock!(root, bytes, expected, :offline)
  end

  # The separate host is absent when running the check-only script.
  @compile {:no_warn_undefined, Ternlo.ProviderLoader}
  def load_inert(root, pins), do: load(root, pins, :inert)
  def load_otp(root, pins), do: load(root, pins, :otp)

  defp load(root, pins, profile) do
    alias Ternlo.ProviderLoader

    with true <- ProviderLoader.fresh?(),
         {expected, entries} <- snapshot(root),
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
  defp snapshot(root) do
    app = package(root, @root, "root", "member")
    packages = directory(root, "packages", ["member"])
    member = package(Path.join(packages, "member"), @member, "workspace", "std.provider")
    api = provider()
    checked = check(member.source, "member", "verify", "std.provider", api)

    entry =
      check(
        app.source,
        "app",
        "run",
        "member",
        Map.put(api, "member", Imports.interface(checked))
      )

    lock =
      Ecosystem.lock_data(@root, %{"app" => app, "member" => member}, %{}) |> Registry.encode()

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
  defp provider do
    {:ok, tree} =
      Ternlo.parse("""
      module spec
      pub opaque type VerifyGrant { Hidden }
      pub type ProviderError { Rejected, Unavailable, UnknownOutcome }
      pub fn verify#{@signature} { () }
      """)

    [grant, error, fun] = tree.fields.items

    grant = %{
      grant
      | kind: :opaque,
        fields: Map.take(grant.fields, [:name, :public, :attributes, :params])
    }

    fun = put_in(fun.fields.name.text, "std.provider.verify")
    %{"std.provider" => [grant, error, put_in(fun.fields.body, nil)]}
  end

  defp check(source, mod, name, dependency, api) do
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
