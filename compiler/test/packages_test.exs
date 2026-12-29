defmodule Ternlo.PackagesTest do
  use ExUnit.Case, async: true
  alias Ternlo.Packages
  @moduletag :tmp_dir
  @root Path.expand("../../examples/packages", __DIR__)
  setup %{tmp_dir: dir} do
    File.cp_r!(@root, dir)
    {:ok, root: dir}
  end

  test "lock is deterministic, transitive and produces no host package modules", %{root: root} do
    digest = Packages.lock(root)
    plan = Packages.verify(root)
    assert plan.digest == digest
    assert Packages.lock(root) == digest
    assert Map.keys(plan.workers) == ["calibrate"]

    assert %{"packages" => [%{"name" => "bias"}, %{"dependencies" => ["bias"]}]} =
             JSON.decode!(plan.lock)

    assert [%{name: "reader.app"}] = Ternlo.CLI.compile(root)
    assert :code.is_loaded(:"pkg.calibrate") == false
    assert :code.is_loaded(:"pkg.bias") == false
    assert_raise Mix.Error, ~r/K6002/, fn -> Mix.Tasks.Ternlo.Run.run([root]) end

    assert_raise Mix.Error, ~r/K6002/, fn ->
      Mix.Tasks.Ternlo.Run.run(["--approve-lock", digest, "--worker-image", "latest", root])
    end
  end

  test "transitive source and lock drift fail frozen builds without rewriting", %{root: root} do
    lock = Path.join(root, "project.lock")
    source = Path.join(root, "packages/bias/worker.ternlo")
    original = File.read!(lock)
    File.write!(source, String.replace(File.read!(source), "+ 1", "+ 2"))
    assert_raise Mix.Error, ~r/K6001/, fn -> Ternlo.CLI.compile(root) end
    assert File.read!(lock) == original
    refute Packages.lock(root) == Packages.digest(original)

    assert_raise Mix.Error, ~r/K6002/, fn ->
      Mix.Tasks.Ternlo.Run.run(["--approve-lock", Packages.digest(original), root])
    end

    File.write!(lock, "{}")
    assert_raise Mix.Error, ~r/K6001/, fn -> Packages.verify(root) end
    File.rm!(lock)
    assert_raise Mix.Error, ~r/K6001/, fn -> Ternlo.CLI.check(root) end
  end

  test "manifest privileges, loose versions, arbitrary paths and links fail closed", %{root: root} do
    path = Path.join(root, "project.toml")
    text = File.read!(path)

    for {x, y} <- [
          {"isolated", "host"},
          {"1.0.0", "*"},
          {"packages/", "../"},
          {"[dependencies]", "grant = \"output\"\n[dependencies]"}
        ] do
      File.write!(path, String.replace(text, x, y))
      assert_raise Mix.Error, ~r/K6001/, fn -> Packages.lock(root) end
    end

    File.write!(path, text)
    file = Path.join(root, "packages/bias/worker.ternlo")
    File.rename!(file, file <> ".real")
    File.ln_s!(file <> ".real", file)
    assert_raise Mix.Error, ~r/K6001/, fn -> Packages.lock(root) end
  end

  test "dependencies cannot add executable declarations or undeclared edges", %{root: root} do
    file = Path.join(root, "packages/bias/worker.ternlo")
    text = File.read!(file)

    for bad <- [
          text <> "\nfn extra() { () }",
          String.replace(text, "pure fn", "fn"),
          String.replace(text, "value + 1", "value / 2"),
          String.replace(text, "pub pure", "import pkg.other\npub pure")
        ] do
      File.write!(file, bad)
      assert_raise Mix.Error, ~r/K6001/, fn -> Packages.lock(root) end
    end
  end

  test "broker denies changed artifacts, indirect package calls and invalid scopes", %{root: root} do
    plan = Packages.verify(root)
    {bytes, hash} = plan.workers["calibrate"]

    cap =
      :ternlo_worker.open({"invalid", Map.put(plan.workers, "tampered", {bytes <> <<1>>, hash})})

    d = :ternlo_rt.deadline(1000)

    for name <- ["tampered", "bias", "unapproved"] do
      assert {:error, :Denied} = :ternlo_worker.call(cap, name, 20, d)
    end

    assert {:error, :Denied} = :ternlo_worker.call(:denied, "calibrate", 20, d)
    assert {:error, :Denied} = :ternlo_worker.call(cap, "calibrate", Integer.pow(2, 65), d)
    assert {:error, :Unavailable} = :ternlo_worker.call(cap, "calibrate", 20, d)
    :ternlo_worker.stop(cap)
    assert {:error, :Unavailable} = :ternlo_worker.call(cap, "calibrate", 20, d)

    assert {:error, [%{code: "E1001"}]} =
             Ternlo.check(~S"""
             module invalid
             fn f(g: Grants, s: Secret<Int>) { g.packages.call("calibrate", s, Deadline.after_ms(100)) }
             """)
  end

  test "independent artifact verification rejects edits and additions", %{root: root} do
    dir = Path.join(root, "artifacts")
    File.mkdir!(dir)
    files = Ternlo.Artifacts.files(root)
    for {name, bytes} <- files, do: File.write!(Path.join(dir, name), bytes)
    assert Ternlo.Artifacts.verify(root, dir) == map_size(files)

    for name <- ["reader.app.beam", "calibrate.tlw", "ternlo_worker.beam"] do
      path = Path.join(dir, name)
      File.write!(path, "changed")
      assert_raise Mix.Error, ~r/K6003/, fn -> Ternlo.Artifacts.verify(root, dir) end
      File.write!(path, files[name])
    end

    File.write!(Path.join(dir, "extra.beam"), "extra")
    assert_raise Mix.Error, ~r/K6003/, fn -> Ternlo.Artifacts.verify(root, dir) end
  end

  @tag :linux_worker
  test "Linux worker uses a pinned image, enforces bounds and is cleaned up", %{root: root} do
    image = System.fetch_env!("TERNLO_WORKER_IMAGE")
    workers = Packages.verify(root).workers
    config = {image, workers}

    assert {"Calibrated reading 42\n", 0} =
             Ternlo.VM.run(Ternlo.CLI.compile(root), ["supervisor", "output"], "", config)

    host = :ternlo_rt.open([:supervisor, :output, {:packages, config}])
    {:ok, {:Grants, _, _, _, cap}} = :ternlo_rt.grants(host)
    assert {:error, :TimedOut} = :ternlo_worker.call(cap, "calibrate", 2, :ternlo_rt.deadline(0))
    assert {:ok, -6} = :ternlo_worker.call(cap, "calibrate", -4, :ternlo_rt.deadline(5000))

    assert {:error, :Unavailable} =
             :ternlo_worker.call(
               cap,
               "calibrate",
               9_223_372_036_854_775_807,
               :ternlo_rt.deadline(5000)
             )

    assert :ok = :ternlo_rt.revoke(host, :packages)

    assert {:error, :Unavailable} =
             :ternlo_worker.call(cap, "calibrate", 2, :ternlo_rt.deadline(5000))

    :ternlo_rt.stop(host)
    missing = :ternlo_worker.open({"sha256:" <> String.duplicate("0", 64), workers})

    assert {:error, :Unavailable} =
             :ternlo_worker.call(missing, "calibrate", 1, :ternlo_rt.deadline(5000))

    :ternlo_worker.stop(missing)
  end
end
