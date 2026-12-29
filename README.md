# Ternlo

Ternlo compiles statically checked programs to BEAM for the Erlang VM. It combines pattern matching and supervised actors with explicit capabilities and mandatory error handling. The M18 development preview includes a persistent warehouse example. Its local experiments establish no production service guarantee.

## Try a pure function

The core example adds a list by matching an empty list or a head and tail. Calling `total([2, 3])` starts with the default accumulator and returns 5.

```ternlo
pub pure fn total(xs: List<Int>, acc: Int = 0) -> Int {
    match xs {
        [] => acc,
        [head, ..tail] => total(tail, acc: acc + head),
    }
}
```

From a full source checkout with Erlang/OTP 29.0.5 and Elixir 1.20.4 installed, run the example tests.

```sh
cd compiler
mix compile --warnings-as-errors
bin/ternlo test ../examples/core/src
```

Look for eight passing tests. Explore `examples/core/src/collections.ternlo`, then `compiler/README.md` for builds, `compiler/TOOLS.md` for the editor and CLI, and `examples/durable/README.md` for recovery. The design archive records language decisions and historical targets. Check implemented behavior against source and tests.

## Participate

Start with [contributing](CONTRIBUTING.md), [project policy](PROJECT.md) and [agent instructions](AGENTS.md). Find work in [issues](https://github.com/gonz0w/Ternlo/issues) and [milestones](https://github.com/gonz0w/Ternlo/milestones). Follow the [security policy](SECURITY.md) for private reports.

Original source and documentation use [BSD-3-Clause](LICENSE). The [Agent Temper bundle](.agent-temper/SOURCE.md) retains its [own license](.agent-temper/LICENSE).
