# Ternlo

**Write the recovery path in the same language as the happy path.**

Ternlo is a statically checked language for the Erlang VM. It compiles to BEAM, pairs supervised actors with pattern matching, and makes you handle errors and pass permissions explicitly.

[Get started](docs/start.md) · [Design decisions](docs/decisions.md) · [Language reference](design/README.md) · [Ternlo-Web](https://github.com/gonz0w/Ternlo-Web) · [Roadmap](https://github.com/gonz0w/Ternlo/milestones)

## A worker dies halfway through a transfer

Seven units have left one depot. The worker crashes before it can confirm delivery to the next. **What should its replacement do?**

Start with what the warehouse knows. Each depot keeps two numbers, the stock available now and the space held for possible refunds. Here’s the [actual stock actor](examples/durable/audit/persistent.ternlo).

```ternlo
module warehouse.stock
import warehouse.events as codec

pub persistent actor Stock {
    state balance: (Int, Int) = (100, 0)
    snapshot every 3
    apply(change: codec.Change) {
        let (available, held) = balance
        let (delta, reserved) = codec.deltas(change)
        (available + delta, held + reserved)
    }
}
```

The host supplies committed history. Ternlo generates the code to check replay positions and rebuild the balance from a snapshot and later events. The [transfer logic](examples/durable/saga/README.md) answers a different question. If the journal records only the debit, resume the credit with the same key. If it also records success, there’s nothing left to send.

[Trace the seven units through a crash](docs/decisions.md#follow-seven-units) or [try a smaller first program](docs/start.md).

## Run it locally

Use Git, Erlang/OTP 29.0.5 and Elixir 1.20.4 with Mix. These checks run locally without a database or cloud account.

```sh
git clone https://github.com/gonz0w/Ternlo.git
cd Ternlo/compiler
mix compile --warnings-as-errors
bin/ternlo test ../examples/core/src
mix test test/persistent_test.exs test/saga_test.exs --warnings-as-errors
```

Look for a passing core test summary, then a second summary with no failures. The recovery tests replay depot histories, reject gaps and exercise duplicate deliveries. [Write your own module](docs/start.md) or [open the REPL and set up your editor](compiler/TOOLS.md).

## Explore by building

[Find a tool by task](docs/tasks.md) to check a program, fix an editor error or trace a transfer without starting services.

| I want to… | Start here |
| --- | --- |
| Model data and catch mistakes before runtime | [Records and generics](examples/core/src/model.ternlo) · [Cases the checker rejects](fixtures/v1/README.md) |
| Check the scope of a proposed guarantee | [Formal verification contract](docs/verification.md) |
| Give a process access to one file | [Read leases](examples/resources/README.md) · [Package approvals](compiler/PACKAGES.md) |
| Recover a delayed message after a crash | [Durable mailboxes](examples/mailbox/README.md) · [Actor discovery](design/m19-discovery.md) |
| Build a service | [Sensor REST API](examples/rest/README.md) · [Warehouse](examples/durable/README.md) |
| Build for the browser | [Ternlo-Web](https://github.com/gonz0w/Ternlo-Web) is a companion project exploring HTML-first apps. Try its [local starter](https://github.com/gonz0w/Ternlo-Web/blob/main/CONTRIBUTING.md#loopback-starter). |

**Development preview.** Expect changes to the language and generated code. The [compiler guide](compiler/README.md) describes what runs today. The [design archive](design/README.md) also includes proposals. Local recovery experiments establish no production availability guarantee.

## Help shape Ternlo

Try breaking an example. If the compiler surprises you, [open an issue](https://github.com/gonz0w/Ternlo/issues) with the smallest program you can share, the result you expected and what happened. Report security concerns [privately](SECURITY.md).

[Contributing](CONTRIBUTING.md) · [Project policy](PROJECT.md) · [Agent instructions](AGENTS.md) · [BSD-3-Clause](LICENSE) · [Agent Temper attribution](.agent-temper/SOURCE.md) and [license](.agent-temper/LICENSE)
