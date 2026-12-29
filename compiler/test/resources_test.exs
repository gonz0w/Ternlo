defmodule Ternlo.ResourcesTest do
  use ExUnit.Case, async: true
  @moduletag :tmp_dir
  @fixture Path.expand("../../examples/resources", __DIR__)

  test "leases cannot escape through bindings, callbacks, storage or generic calls" do
    for expr <- [
          "file",
          "[file]",
          "Some(file)",
          "identity(file)",
          "() => file.read_all(1)",
          "\"{file}\"",
          "let x = file\n()"
        ] do
      source = """
      module scopes
      fn identity<T>(x: T) -> T { x }
      fn bad(g: ReadFile) -> Unit ! CallError {
          using file = g.open_read()? {
              #{expr}
          }
      }
      """

      assert {:error, [%{code: "E6001"}]} = Ternlo.check(source)
    end

    assert {:error, [%{code: "E6002"}]} =
             Ternlo.check("module scopes\nfn f(g: ReadFile) { using f = g.open_read()? { () } }")
  end

  test "sealed Sendable is checked recursively at direct calls and via function values" do
    lib = "module lib\npub pure fn checked<T: Sendable>(v: T) -> T { v }"

    for t <- ["Secret<String>", "List<Output>", "ReadFile", "Packages", "fn() -> Unit", "Wrapped"] do
      for body <- ["checked(x)", "let f = checked\nf(x)"] do
        app =
          "module app\nimport lib.{checked}\ntype Wrapped { hide: Option<ReadFile> }\nfn bad(x: #{t}) {\n#{body}\n}"

        assert {:error, "app", [%{code: "E5005"}]} =
                 Ternlo.Project.check(%{"app" => app, "lib" => lib})
      end
    end

    assert {:ok, _} = Ternlo.check(lib <> "\nfn safe<U: Sendable>(x: U) { checked([x]) }")

    assert {:error, [%{code: "E5005"}]} =
             Ternlo.check(lib <> "\nfn unsafe<U>(x: U) { checked(x) }")

    assert {:error, _} = Ternlo.check("module demo\ntype Sendable { x: Int }")
  end

  test "OTP owns descriptors and cleans up after untrappable borrower death", %{tmp_dir: dir} do
    for a <- Ternlo.CLI.compile(Path.join(@fixture, "src")),
        do: File.write!(Path.join(dir, a.name <> ".beam"), a.beam)

    Ternlo.VM.copy_runtime(dir)

    {log, status} =
      System.cmd(
        "erl",
        [
          "+S",
          "2:2",
          "-boot",
          "start_clean",
          "-noshell",
          "-pa",
          dir,
          "-eval",
          File.read!(Path.join(@fixture, "verify.erl")),
          "-extra",
          Path.join(@fixture, "input.txt")
        ],
        cd: dir,
        stderr_to_stdout: true
      )

    assert status == 0, log
    assert log =~ "two leases reclaimed"
  end

  test "a failed acquisition registers nothing and an old lease cannot be reused", %{tmp_dir: dir} do
    path = Path.join(dir, "sample")
    grant = :ternlo_resource.open(path)
    on_exit(fn -> :ternlo_resource.stop(grant) end)

    assert {:ternlo_return, :Unavailable} =
             catch_throw(:ternlo_resource.using(grant, fn _ -> flunk() end))

    assert %{opened: 0, active: 0} = :ternlo_resource.stats(grant)
    File.write!(path, "ok")

    stale =
      :ternlo_resource.using(grant, fn lease ->
        task = Task.async(fn -> :ternlo_resource.read_all(lease, 2) end)
        assert {:error, :Denied} == Task.await(task)
        lease
      end)

    assert {:error, :Denied} = :ternlo_resource.read_all(stale, 2)
    :ternlo_resource.stop(grant)
  end

  test "release failures surface on success and never replace a primary error" do
    grant = {:input, pid, _} = :ternlo_resource.open(Path.join(@fixture, "input.txt"))

    for mode <- [:success, :error] do
      thrown =
        catch_throw(
          :ternlo_resource.using(grant, fn _ ->
            # Inject a failed close into this test-only owner, after closing the real fd.
            :sys.replace_state(pid, fn %{stack: [{i, p, r, fd}]} = s ->
              :ok = :file.close(fd)
              %{s | stack: [{i, p, r, :invalid_descriptor}]}
            end)

            if mode == :error, do: throw({:ternlo_return, :Overloaded}), else: :unit
          end)
        )

      assert thrown == {:ternlo_return, if(mode == :error, do: :Overloaded, else: :Unavailable)}
    end

    assert %{failures: 2, active: 0} = :ternlo_resource.stats(grant)
    :ternlo_resource.stop(grant)
  end
end
