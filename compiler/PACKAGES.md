# Ternlo packages · M11 preview

Run from the compiler directory with `bin` on PATH. Start with the [multi-sensor example](../examples/rest-packages/README.md). Use `ternlo pkg help` for package commands and `ternlo pkg std` for the bundled standard library groups.

## Trust model

Only link **reviewed first-party Ternlo sources** into a host VM. Trusted inputs include the operator, checkout, root policy and review receipt, compiler and runtime. Treat each publisher pin as a trust decision. Registry signatures establish which key signed a bundle. They do not establish the owner's real-world identity or the safety of the code. Use the separate [M6 worker profile](../examples/packages/README.md) for supported untrusted integer programs. Mixing the two manifest formats is rejected.

The checker examines capability types, inferred types, selected runtime operations and standard library imports. The root's `allow` policy caps each dependency independently, including transitive packages. Supported declarations are `database`, `http`, `input`, `output`, `supervisor`, `packages`, `service` and `grants`. M12 reserves aggregate Grants for the root application. Dependencies must accept scoped handles even if an allow list includes grants. Declarations are static review aids. The actual host grants and explicitly passed handles still control access. Callbacks can delegate effects. This model provides no per-library OS sandbox or general information-flow proof.

## Create and review

```sh
export PATH="$PWD/bin:$PATH"
ternlo new --template workspace demo
ternlo pkg review demo
# Inspect the sources, capabilities, publisher pins and ternlo.lock.
ternlo pkg approve demo REVIEWED_SHA256
ternlo pkg verify demo
ternlo test demo
```

The template copies the packaged sensor example and resolves a fresh lock. Replace `REVIEWED_SHA256` with the digest you have inspected. Keep the approval receipt under trusted review. In CI set `TERNLO_APPROVED_LOCK` to an independently protected digest for an additional check. A receipt supplied by an untrusted checkout cannot authorize itself. Check, build, run, test, verify, release, docs and REPL use offline verification. Formatting can run before approval. After saving source changes run `ternlo pkg resolve ROOT` or `ternlo lock ROOT`, inspect the diff and approve the new digest. A failed resolution leaves the previous lock unchanged.

## Manifests and resolution

A [member manifest](../examples/rest-packages/packages/sensor_client/ternlo.json) contains name, exact version, direct dependency ranges and capabilities. The [root](../examples/rest-packages/ternlo.json) can additionally declare workspace members under `packages/NAME`, per-package allowances, a registry and a map of trusted publishers. Each package's `src/` holds only Ternlo source files, including tests. Direct imports must agree with dependency declarations. No install hooks, precompiled dependencies or native libraries are accepted.

Use lowercase package names with underscores or digits. Versions use SemVer without build metadata. Requirements support exact versions, comparison operators, Elixir's pessimistic operator, combinations with `and` and `or`, and caret compatibility including zero-major versions. Prereleases require an explicit prerelease constraint. The resolver selects one version per name, prioritizes declared local members, tries registry versions in descending order and backtracks on version conflicts. Cycles, duplicate modules, unused members and undeclared edges fail. Limits include 64 dependencies plus the root, 512 solver states, 256 versions per index, 64 source files per package, 1 MiB per source and 2 MiB per signed bundle.

The canonical lock includes the compiler version, OTP major, source identities, edges, requested capabilities, standard imports, publisher pins, web configuration, schema, migrations and named SQL digests. Workspace hashes cover the canonical manifest and sources. Registry hashes cover the signed envelope. Standard packages ship with the compiler as collections, values, testing and web. They share the compiler's version. Build output and service releases include the approved lock and a CycloneDX 1.5 JSON inventory of application source packages. The inventory excludes the host OS, OTP installation and native libraries.

## Publish and consume

```sh
r=../examples/rest-packages
private="$(mktemp -d)"
ternlo pkg keygen "$private/keys"
for name in sensor_validation sensor_client sensor_middleware
do
  ternlo pkg publish "$r" "$name" _build/local-registry "$private/keys/signing.key"
done
```

Key generation prints a Base64 public key. Keep the separate signing key private and outside source control. For repeat publishing retain it in protected storage. Publication signs canonical package contents with Ed25519 through OTP, writes `NAME/VERSION.json` and updates `NAME/index.json` in a local directory. Repeating the same bytes is idempotent. Changed content requires a fresh version. Serialize writes to a registry. Serve that directory through a trusted static HTTPS host for remote readers. The CLI publishes to a filesystem, with no hosted account service or remote write API.

For a separate consumer, copy only `src`, `web.json`, `sql` and the root manifest. Remove `workspace`, set `registry` to an absolute local directory, a path relative to the consumer or an HTTPS base URL, and add `publishers` mapping **each** dependency name to its independently verified Base64 public key. Keep `allow`. Then resolve, review, approve and test. A fresh checkout with a committed lock can use `ternlo pkg fetch ROOT` to restore exact signed objects into `.ternlo/` without reselecting versions. Cache contents are rechecked before use. Ignore that directory in source control.

Only resolution and fetch access the registry. HTTPS uses curl with its normal certificate checks. The version index is a discovery hint. An outdated index can hide a release. Each selected bundle must match its requested name, version and pinned key. Locked fetch also verifies its digest. No public registry or transparency service is assumed.

## Audit and documentation

```sh
ternlo pkg audit "$r"
ternlo pkg audit "$r" advisories.json
ternlo pkg sbom "$r" _build/sensors.cdx.json
ternlo pkg docs "$r" sensor_client _build/client-api
```

The first audit checks the local graph and prints capability requests. The optional feed is a JSON array supplied by the operator. A matching advisory fails the command. For example, this synthetic entry exercises the matching code.

```json
[{"id":"TEST-ONLY","package":"sensor_client","affected":"< 2.0.0"}]
```

No automatic vulnerability feed is included. The [integration test](test/tools/registry.py) demonstrates a complete local publishing and HTTPS consumption workflow.
