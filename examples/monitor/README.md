# Supervised sensor monitor

This finite demo uses local binary fixtures. [main.ternlo](src/main.ternlo) decodes frames and delegates each sensor to its own OTP worker. [cache.ternlo](src/cache.ternlo) defines the protocol and supervisor. Relative links in src reuse the [M3 wire decoder](../sensors/src/wire.ternlo) and [M4 alert function](../alerts/src/alerts.ternlo).

Run from the repository root with Elixir 1.20 and OTP 29.

```sh
cd compiler
mix ternlo.run --allow-supervisor --allow-output ../examples/monitor/src
```

Expected output

```text
west: 30 C (sequence 8)
east: 34 C (sequence 9)
```

Each frame contains version 1, a 32-bit sequence and signed 16-bit temperature in tenths of a degree. Invalid frames return false from publish and leave state untouched. Only strictly newer readings replace the cache. The alert formatter uses integer division for whole degrees. The monitor sends updates asynchronously and reads both instances against one absolute deadline. It closes the tree before returning. No external alert service or physical sensor is involved.

## Verify recovery and overload

From compiler/ run

```sh
mix test test/actors_test.exs --warnings-as-errors
mix ternlo.build --out _build/monitor ../examples/monitor/src
erl -boot start_clean -noshell -pa _build/monitor -eval "$(cat ../examples/monitor/verify.erl)"
```

The [trusted harness](verify.erl) suspends west while east continues to process requests. An admitted ask expires while queued. Of 32 concurrent publishers, seven can fill the remaining slots and 25 receive Overloaded. The harness checks the actual queue length, resumes west and verifies credit recovery. It kills west and confirms that the old handle fails, the replacement starts empty and east keeps its state. Four failures inside ten seconds exhaust the budget of three restarts. It also tests missing grants and revokes live output and supervision grants.

## M5 contracts

- Actor state and handlers are concrete and pure. Each on path ends with next(state). Each ask path ends with reply(value, state). The compiler rejects secrets, grants, functions, actor handles and pending Results in message payloads, replies and state, including nested fields.
- Send success means admission. Each instance has a separate atomic credit count covering queued and executing requests. Ask requires a Deadline from Deadline.after_ms. An expired queued request is discarded on dequeue. A timeout during execution can leave the outcome unknown. There is no automatic replay.
- Resolve selects the current child once. A handle stays pinned to that instance. After restart, resolve again for a fresh handle. CallError cases are Unavailable, Overloaded, TimedOut, Denied and InvalidPolicy. Qualify them in patterns, for example CallError.TimedOut.
- The local host permits up to four live trees, 16 children per tree, 1–1024 credits per child and 0–10 restarts per 1–60 whole seconds. Strategies are OneForOne, OneForAll and RestForOne. Per-child shutdown is 1–5000 ms and defaults to one second.
- The launcher requires explicit supervisor and output grants. The output grant allows 64 lines per run, up to 1024 UTF-8 bytes per line, with control characters rejected. Only the host holds revocation authority. The host closes outstanding trees on exit.
- This preview trusts the compiler, OTP runtime, host and all application code. The handles are opaque to Ternlo programs. Native Erlang harnesses can inspect runtime internals for testing. OS isolation for untrusted packages is a separate milestone.
