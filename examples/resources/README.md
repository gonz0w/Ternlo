# Read leases on OTP

From compiler/ run

```sh
mix ternlo.run --allow-supervisor --allow-output --read-file ../examples/resources/input.txt ../examples/resources/src
mix ternlo.build --out _build/resources ../examples/resources/src
mix ternlo.verify ../examples/resources/src _build/resources
erl -boot start_clean -noshell -pa _build/resources -eval "$(cat ../examples/resources/verify.erl)" -extra ../examples/resources/input.txt
```

The [reader](src/main.ternlo) returns owned Bytes after release. The host supplies a ReadFile grant for one operator-selected path. No arbitrary path enters the Ternlo API. Choose a regular file in a trusted directory. The owner rejects a final symlink and checks device and inode on open. This grant is path-based and does not freeze the file contents across acquisitions.

A `using` block requires `! CallError` and `grant.open_read()?`. The lease binding can only receive `read_all(limit)`. The checker rejects aliasing, generic forwarding, returns, captures and aggregation. Reads start at byte zero, allow at most 1 MiB, and detect excess input by reading one extra byte. A missing grant returns Denied, a missing file returns Unavailable and excess data returns Overloaded. No file grant is implied by an output grant.

The [resource owner](../../compiler/src/ternlo_resource.erl) holds up to 32 descriptors and checks borrower identity per read. Explicit release precedes normal return, propagation or fault unwinding. A release error after success becomes Unavailable. A primary error survives a secondary cleanup failure, which increments a counter without recording data. An owner timeout invalidates the owner and its outstanding leases. Process monitors reclaim nested leases in reverse order on borrower death. VM or machine loss is outside the cleanup guarantee.

[verify.erl](verify.erl) uses a trusted callback in [probe.ternlo](src/probe.ternlo) to pause a borrower with two files open. It kills the borrower, checks both descriptors were closed, and verifies revocation. The [resource tests](../../compiler/test/resources_test.exs) also exercise failed acquisition, stale handles, cleanup faults and sealed generic bounds.
