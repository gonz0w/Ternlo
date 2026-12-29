# Locked calibration worker

The trusted [host](src/main.ternlo) calls the direct package [calibrate](packages/calibrate/worker.ternlo). Its private dependency [bias](packages/bias/worker.ternlo) adds one before the calibration doubles the reading. Input 20 produces 42. Only the host compiles to BEAM. The worker compiler links the checked dependency graph into a bounded integer program for a separate Linux container. This preview does not run general third-party BEAM, native libraries, Hex packages or build scripts.

## Reproduce from compiler/

Use Elixir 1.20, OTP 29, Zig 0.16 and a trusted local Linux Docker daemon on /var/run/docker.sock. The profile test additionally uses Python 3. The image build uses a static executable and FROM scratch. There are no registry pulls or package downloads.

```sh
mix ternlo.check ../examples/packages
mix ternlo.build --out _build/packages ../examples/packages
mix ternlo.verify ../examples/packages _build/packages
image=$(sh worker/build.sh)
python3 worker/verify.py "$image"
TERNLO_WORKER_IMAGE="$image" mix test --warnings-as-errors --include linux_worker
```

Review the manifest, dependencies and [lock](project.lock) before approval. For this checked-in OTP 29 example, the reviewed lock digest is pinned below. A changed dependency requires a new review.

```sh
mix ternlo.run --allow-supervisor --allow-output \
  --approve-lock e0e1c5f0aa96ce283ea4800efeb257d95bf185ade14851fd42b38e9e1a678e58 \
  --worker-image "$image" ../examples/packages
```

Expected output is `Calibrated reading 42`. Omitting either approval or using a mutable image tag fails. A missing Docker engine or image cannot enable host execution. The operator is responsible for trusting the exact worker image and daemon. Lock hashes identify content and do not establish publisher identity.

## Package format and limits

- Use a project root containing project.toml, project.lock and trusted src/. Supply dependency sources separately under packages/NAME. Each dependency has project.toml and one worker.ternlo module named pkg.NAME. Only a reviewed first-party tree should be passed to the standalone source compiler.
- The strict TOML subset accepts name, exact numeric version and an optional [dependencies] section. Use the inline fields in the order shown in [project.toml](project.toml). Sources must be canonical root-relative packages/NAME directories and mode must be isolated. No install commands or grant declarations are accepted. Declared edges must match imports. Limits are 64 packages, 16 levels and 8192 bytes per manifest or worker source.
- Run `mix ternlo.lock ../examples/packages` **only to create or deliberately update** the graph. Other commands verify it without changes. The lock includes exact identities, transitive edges, metadata, source and linked program SHA-256 digests, OTP target and protocol. Private libraries are linked into the direct artifact. Only direct dependencies receive broker entries.
- Version TLW1 accepts one public pure run function taking and returning Int, using nonnegative integer literals, the parameter, addition, subtraction, multiplication and direct dependency calls. The worker uses signed 64-bit integers, checked overflow, 128 stack slots and at most 4096 bytes of straight-line instructions. An invalid or missing reply fails the call. No retries.
- The [OTP broker](../../compiler/src/ternlo_worker.erl) checks the grant, package, digest, integer range and deadline. It admits one outstanding request and up to 32 attempts per grant. Each call has a fresh channel, a nonce, a fixed-size reply and a five-second ceiling. No payload is passed in process arguments. The worker receives the request only after its isolation checks succeed.
- The [Linux worker](../../compiler/worker/worker.c) drops inherited descriptors above stderr, clears its environment, checks non-root identity and no-new-privileges, sets resource limits and installs a seccomp allowlist for read, write and exit. It checks that file opening, sockets, process creation and execution are denied. Docker additionally supplies a read-only filesystem, no host mounts, no network, no capabilities, one PID, half a CPU and 32 MiB memory with no extra swap. The process sets a 16 MiB address-space limit, two CPU seconds and an independent five-second alarm.
- [verify.py](../../compiler/worker/verify.py) checks the container settings and observes idle termination and removal. This was exercised with Linux ARM64 containers on Docker Desktop. Other architectures, Docker policies and operating systems require independent validation. This is a development profile, not a production isolation certification.

The build directory contains the host module, canonical metadata, runtime modules, direct .tlw programs and a packages.lock snapshot. Verification compares the complete directory with a fresh build, including unexpected files. Use a dedicated directory. The launcher recompiles from verified sources and uses a private staging directory. It never executes a deployment directory supplied by the package.
