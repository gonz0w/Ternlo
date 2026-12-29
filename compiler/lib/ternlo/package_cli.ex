defmodule Ternlo.PackageCLI do
  @moduledoc "Explicit registry operations and offline package review."
  alias Ternlo.{Ecosystem, Registry, Project}

  @help """
  ternlo pkg resolve|fetch|review|verify ROOT
  ternlo pkg approve ROOT SHA256
  ternlo pkg audit ROOT [ADVISORIES.json]
  ternlo pkg sbom ROOT OUTPUT.json
  ternlo pkg test ROOT NAME
  ternlo pkg docs ROOT NAME OUTPUT
  ternlo pkg keygen NEW_PRIVATE_DIRECTORY
  ternlo pkg publish ROOT NAME LOCAL_REGISTRY SIGNING_KEY
  ternlo pkg std
  """
  def run([]), do: IO.puts(@help)
  def run(["help"]), do: IO.puts(@help)
  def run(["std"]), do: IO.write(Registry.encode(Ternlo.Stdlib.groups()))
  def run(["keygen", dir]), do: IO.puts(Registry.keygen(dir))
  def run(["resolve", root]), do: show(Ecosystem.resolve(root))
  def run(["review", root]), do: show(Ecosystem.verify(root, :review))
  def run(["fetch", root]), do: show(Ecosystem.verify(root, :fetch))
  def run(["approve", root, hash]), do: show(Ecosystem.approve(root, hash))
  def run(["verify", root]), do: show(Ecosystem.verify(root))

  def run(["sbom", root, out]) do
    bytes = Ecosystem.verify(root) |> sbom() |> Registry.encode()
    Registry.replace(out, bytes)
    IO.puts("Wrote #{out}")
  end

  def run(["audit", root]), do: audit(Ecosystem.verify(root), nil)

  def run(["audit", root, advisories]),
    do: audit(Ecosystem.verify(root), Registry.decode(Registry.read(advisories)))

  def run(["publish", root, name, registry, key]) do
    p = Ecosystem.verify(root)
    package = lookup(p, name)
    unless package.origin == "workspace", do: Registry.fail("publish a local workspace member")
    digest = Registry.publish(package.body, registry, key)
    IO.puts("Published #{name}@#{package.m["version"]} SHA-256 #{digest}")
  end

  def run(["test", root, name]) do
    p = Ecosystem.verify(root)
    modules = closure(p, name) |> Enum.flat_map(&p.all[&1].modules)
    selected = Enum.filter(p.entries, &(Ternlo.Checker.Imports.name(&1.checked.tree) in modules))

    case Project.compile(selected, :test) do
      {:ok, artifacts} ->
        tests = lookup(p, name).modules

        artifacts =
          Enum.map(artifacts, fn a ->
            if a.name in tests, do: a, else: put_in(a.manifest.tests, [])
          end)

        count = Enum.sum_by(artifacts, &length(&1.manifest.tests))
        if count == 0, do: Registry.fail("no tests in #{name}")
        {log, status} = Ternlo.TestRunner.run(artifacts)
        IO.write(log)
        if status != 0, do: Mix.raise("package tests failed")
        IO.puts("#{count} tests passed")

      {:error, file, ds} ->
        Ternlo.CLI.errors(ds, file)
        Mix.raise("package compilation failed")
    end
  end

  def run(["docs", root, name, out]) do
    pkg = lookup(Ecosystem.verify(root), name)
    Ternlo.Docs.generate(Path.expand(root), out, pkg.modules)
  end

  def run(_), do: Mix.raise(@help)

  defp lookup(p, name), do: p.all[name] || Registry.fail("unknown package #{name}")

  defp closure(p, name) do
    Stream.iterate([name], fn names ->
      Enum.uniq(names ++ Enum.flat_map(names, &Map.keys(lookup(p, &1).m["dependencies"])))
    end)
    |> Enum.at(map_size(p.all))
  end

  defp show(p) do
    for {n, pkg} <- Enum.sort(p.all) do
      IO.puts(
        "#{n}@#{pkg.m["version"]} #{pkg.origin} [#{Enum.join(pkg.m["capabilities"], ", ")}] #{pkg.sha}"
      )
    end

    IO.puts("Lock SHA-256 #{p.digest}")
  end

  defp audit(plan, advisories) do
    show(plan)

    if is_nil(advisories) do
      IO.puts(
        "Integrity, imports, capability policy and approval verified. No advisory feed supplied."
      )
    else
      unless is_list(advisories), do: Registry.fail("expected an advisory list")

      findings =
        for item <- advisories, reduce: [] do
          acc ->
            case item do
              %{"package" => n, "affected" => range, "id" => id}
              when is_binary(n) and is_binary(id) ->
                req = Ecosystem.requirement(range)

                if plan.all[n] && Version.match?(plan.all[n].m["version"], req),
                  do: ["#{n} #{id}" | acc],
                  else: acc

              _ ->
                Registry.fail("invalid advisory")
            end
        end

      if findings != [], do: Registry.fail("advisories matched " <> Enum.join(findings, ", "))
      IO.puts("No matches in #{length(advisories)} supplied advisories")
    end
  end

  def sbom(p) do
    root = p.data["root"]
    packages = Enum.sort(p.data["packages"])
    ref = fn name -> "pkg:generic/ternlo/#{name}@#{p.data["packages"][name]["version"]}" end

    components =
      for {n, item} <- packages, into: %{} do
        props =
          for key <- ~w(origin publisher capabilities stdlib),
              item[key] != nil,
              do: %{"name" => "ternlo:" <> key, "value" => Enum.join(List.wrap(item[key]), ",")}

        {n,
         %{
           "type" => if(n == root, do: "application", else: "library"),
           "name" => n,
           "version" => item["version"],
           "bom-ref" => ref.(n),
           "purl" => ref.(n),
           "hashes" => [%{"alg" => "SHA-256", "content" => item["sha256"]}],
           "properties" => props
         }}
      end

    deps =
      for {n, item} <- packages,
          do: %{
            "ref" => ref.(n),
            "dependsOn" => Map.keys(item["dependencies"]) |> Enum.sort() |> Enum.map(ref)
          }

    %{
      "bomFormat" => "CycloneDX",
      "specVersion" => "1.5",
      "version" => 1,
      "metadata" => %{"component" => components[root]},
      "components" => for({n, _} <- packages, n != root, do: components[n]),
      "dependencies" => deps
    }
  end
end
