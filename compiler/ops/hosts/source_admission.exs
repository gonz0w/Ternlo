defmodule Ternlo.SourceAdmission do
  @moduledoc """
  Explicit offline source check for one verification-only package graph.
  Neither a review lock nor a successful check is an execution permit.
  """
  alias Ternlo.{Checker, Ecosystem, Registry}
  alias Ternlo.Checker.Imports

  @profile :verify_v1
  @declaration """
  module spec
  pub opaque type VerifyGrant { Hidden }
  pub type ProviderError { Rejected, Unavailable, UnknownOutcome }
  pub fn verify(g: VerifyGrant) -> Result<Unit, ProviderError> { () }
  """
  @pins %{profile: @profile, declaration: Registry.hash(@declaration)}
  @permission ["provider_verify"]
  @member %{
    "name" => "sessions",
    "version" => "1.0.0",
    "dependencies" => %{},
    "capabilities" => @permission
  }
  @app Map.merge(@member, %{
         "name" => "app",
         "dependencies" => %{"sessions" => "1.0.0"},
         "workspace" => ["sessions"],
         "allow" => %{"sessions" => @permission}
       })
  @signature %{args: ["VerifyGrant"], result: {"Result", ["Unit", "ProviderError"]}, pure: false}

  # Review returns only canonical candidate metadata. Never resolve or write it.
  def review(root, @profile), do: inspect_source(root, :review)
  def review(_, _), do: {:error, :profile}

  def check(root, @profile, pins) when pins == @pins, do: inspect_source(root, :check)
  def check(_, _, _), do: {:error, :profile}

  defp inspect_source(root, mode) do
    directory(root, ~w(ternlo.json packages src), ~w(ternlo.lock ternlo.approved))
    packages = directory(Path.join(root, "packages"), ["sessions"], [])
    member = directory(Path.join(packages, "sessions"), ~w(ternlo.json src), [])
    app = package(root, @app, "root", "sessions")
    sessions = package(member, @member, "workspace", "std.provider")
    {types, verify} = declaration()

    checked =
      forward(sessions.source, "sessions", "verify", "std.provider", %{
        "std.provider" => [verify | types]
      })

    # Imports.resolve sees all supplied interfaces. Only the member edge
    # gets the provider function. Its canonical type nodes are shared.
    root_api = %{"sessions" => Imports.interface(checked) ++ types}
    entry = forward(app.source, "app", "run", "sessions", root_api)
    if Map.has_key?(entry.functions, "std.provider.verify"), do: reject(:forwarding)

    bytes =
      Ecosystem.lock_data(@app, %{"app" => app, "sessions" => sessions}, %{}) |> Registry.encode()

    case mode do
      :review -> {:review, bytes}
      :check -> approvals(root, bytes)
    end
  rescue
    _ -> {:error, :invalid_source}
  catch
    {:source_rejected, stage} -> {:error, stage}
  end

  defp reject(stage), do: throw({:source_rejected, stage})

  defp directory(path, required, optional) do
    Registry.directory(path)
    unless Enum.sort(File.ls!(path) -- optional) == Enum.sort(required), do: reject(:layout)
    path
  rescue
    _ -> reject(:layout)
  end

  defp read(dir, name, stage) do
    Registry.read(Path.join(dir, name))
  rescue
    _ -> reject(stage)
  end

  # Equality fixes the entire dependency graph, including versions, origins,
  # package permissions and the only allowance. No ambient capability list.
  defp package(dir, expected, origin, dependency) do
    manifest = read(dir, "ternlo.json", :policy) |> Registry.decode()
    unless manifest == expected, do: reject(:policy)
    src = directory(Path.join(dir, "src"), ["main.ternlo"], [])
    source = read(src, "main.ternlo", :source)
    if byte_size(source) > 1_048_576, do: reject(:source)
    body = %{"manifest" => manifest, "files" => %{"main.ternlo" => source}}

    %{
      m: manifest,
      source: source,
      origin: origin,
      modules: [manifest["name"]],
      imports: [dependency],
      sha: Registry.hash(Registry.encode(body))
    }
  end

  defp approvals(root, bytes) do
    unless read(root, "ternlo.lock", :lock) == bytes, do: reject(:lock)
    digest = Registry.hash(bytes)
    unless read(root, "ternlo.approved", :approval) == digest <> "\n", do: reject(:approval)
    unless System.get_env("TERNLO_APPROVED_LOCK") == digest, do: reject(:operator)
    :source_conformant
  end

  defp parse(source) do
    case Ternlo.parse(source) do
      {:ok, tree} -> tree
      _ -> reject(:source)
    end
  end

  defp declaration do
    [grant, error, verify] = parse(@declaration).fields.items

    grant = %{
      grant
      | kind: :opaque,
        fields: Map.take(grant.fields, [:name, :public, :attributes, :params])
    }

    verify = put_in(verify.fields.name.text, "std.provider.verify")
    {[grant, error], put_in(verify.fields.body, nil)}
  end

  defp forward(source, mod, name, dep, api) do
    tree = parse(source)

    expected =
      parse(
        "module #{mod}\nimport #{dep}\npub fn #{name}(g: VerifyGrant) -> Result<Unit, ProviderError> { () }"
      )

    unless header(tree) == header(expected), do: reject(:declaration)

    case Checker.check(tree, source, api) do
      {:error, [%{code: "E2001"} | _]} ->
        reject(:effect)

      {:error, [%{code: "E3001"} | _]} ->
        reject(:result)

      {:error, _} ->
        reject(:type)

      {:ok, checked} ->
        target = dep <> ".verify"

        for key <- [name, target] do
          unless Map.take(checked.functions[key], Map.keys(@signature)) == @signature,
            do: reject(:type)
        end

        # The header fixes one parameter and no other definitions. A
        # single expression leaves no inner binding that could shadow it.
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
            reject(:forwarding)
        end
    end
  end

  # Compare before import rewriting. Leave purity and Result checks to Checker.
  defp header(%{fields: %{name: mod, items: [import_node, %{kind: :function} = fun]}}),
    do: shape([mod, import_node, Map.drop(fun.fields, [:body, :pure])])

  defp header(_), do: reject(:declaration)
  defp shape(%Ternlo.Token{kind: k, text: t}), do: {k, t}
  defp shape(%Ternlo.Node{kind: k, fields: f}), do: {k, shape(f)}
  defp shape(m) when is_map(m), do: Map.new(m, fn {k, v} -> {k, shape(v)} end)
  defp shape(l) when is_list(l), do: Enum.map(l, &shape/1)
  defp shape(other), do: other
end
