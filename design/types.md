# Ternlo · Type system review

Approved rules from the [final round](final-review.md). The examples are specifications for future fixtures.

## 1. What a type means

Check modules in dependency order. A named type has identity from its locked package, module and declaration, plus invariant arguments. Structurally identical records from two modules remain distinct. Opaque constructors and fields are visible only to the owner. A foreign term must pass a decoder before it can inhabit a Ternlo type.

Use rank-1 polymorphism. Named definitions can quantify type parameters. Each reference instantiates those parameters freshly. A callback parameter receives one concrete function type per instantiation. No higher-rank arguments, implicit subtyping between records, universal dynamic fallback or overload search. The only function compatibility widening is a checked pure function used where an ordinary function of the same signature is accepted.

## 2. Inference procedure

1. Bind module names and type constructors, resolve imports, reject cycles between modules and collect signatures. Split local named functions into mutually recursive groups. Require signatures for every public or recursive function. A recursive group must check against its declared signatures. Defer polymorphic recursion.
2. Check an annotated definition with rigid variables for its type parameters. For an inferred private helper give each missing type a fresh variable. Synthesize expression types bottom-up and pass expected types into lambdas, record fields, literals, match arms and empty collections.
3. For a call instantiate the callee, check arity and named defaults, then unify parameter and argument types. Normalize pipelines first while preserving source spans and single left-to-right evaluation. Function values use full arity. A projection such as .id needs a known receiver type.
4. Unification matches equal constructors and arities recursively. Bind an unsolved variable only if it does not occur inside its proposed solution. Reject a rigid-variable mismatch or an infinite type such as the one required by x => x(x). Preserve both contributing source spans.
5. Solve declared interface requirements after substitution. Only the owning module can supply an implementation for a concrete type. Check overlaps when importing a package graph. A generic body uses its declared bounds. A missing bound is a diagnostic. Sealed constraints are compiler decisions.
6. Generalize unresolved type variables on completed private named definitions only when independent of the surrounding environment and free of unresolved obligations. Keep local let bindings monomorphic. Instantiate a named generic at each reference. Require an annotation for an unconstrained None or empty collection by the end of its scope. Never guess a record type from field names.
7. Default whole-number literals to Int, fractions to Float and d literals to Decimal. A literal may satisfy a compatible constrained expected type after a static range check. Do not silently narrow computed numbers. Dynamic construction goes through parse. Reject mixed numeric operands.

### Inference examples

| Source fragment | Expected decision |
|---|---|
| `fn identity(x) { x }` | Infer a private generic identity function |
| `identity(3)` and `identity(true)` | Independent Int and Bool instantiations |
| `let id = x => x` used at Int and Bool | Reject second incompatible use, suggest a named generic |
| `let xs: List<Int> = []` | Resolve the element type from context |
| `let p: Port = 65536` | Reject before lowering |
| `fn bad<T>(x: T) -> String { "{x}" }` | Require printable evidence, never assume it |
| `let xs = [1, true]` | Conflicting element types, no automatic union |

## 3. Purity, closures and grants

Track the function's callable type separately from facts about captures. An ordinary function can perform effects. A pure function may call only checked pure operations, including through bounds. A pure callback converted to an ordinary slot loses its callable purity guarantee at that boundary. No reclassification by inspecting a caller's intent.

Retain capture information through aliases, aggregate construction and generic substitution. Passing an existing capability through a pure identity function neither invokes it nor removes its authority. A handle remains non-serializable. Unknown callable captures disqualify ordinary actor messages. Scoped tasks use their own checked transfer rules. An immutable closure is not automatically safe to send.

## 4. Results and control flow

Treat T ! E as a body convention with external type Result<T,E>. Check the final expression against T and wrap success once. For ?, require an operand Result<U,E> and the nearest enclosing named fallible body with the same E. The success expression becomes U. On failure, release crossed leases and propagate. A lambda never targets its enclosing function's failure boundary. A plain Result-returning body constructs or forwards its Result directly.

**Must-handle rule.** A Result value creates an obligation. Accept exhaustive handling, ?, returning it, or transferring it into an operation with a checked handling contract. A mere read, formatting, unused binding, wildcard or opaque foreign call does not discharge it. At each normally returning path require each obligation to have been handled or transferred. At a branch join retain obligations that are still live on any continuing path. Moving one into a tuple or record transfers it to the corresponding field. Pattern matching can recover it. Reject discarding such a field. A fault terminates the process. This check does not establish that a remote consumer eventually acts.

**Tuple and record transfer.** Evaluate fields and call arguments left to right in written order, even when named fields appear out of declaration order. Until construction or invocation completes, hold each earlier pending field. A later `?` cannot leave it behind. A completed aggregate can pass to a checked parameter, return to the caller or move into a binding. Destructuring assigns each pending field to its pattern. Apply the rule recursively to tuples within records and records within tuples. Require every continuing path to account for every pending binding.

Reject a wildcard or omitted field containing a pending Result, partial selection from an aggregate with pending fields, and an update that could overwrite an obligation. A plain sibling may be ignored. See the [executable examples](../compiler/test/result_transfer_test.exs).

Begin conservatively. Reject storing pending Results in untracked collections, actor state or escaping closures until their consumption can be checked. For a generic parameter that may be discarded, disallow instantiation with a pending obligation unless a checked summary proves handling or forwarding. A concrete example is passing save(user) to a helper that ignores its parameter. Prefer a fallible traversal that returns Result<List<T>, E> over an unchecked List<Result<T,E>>. This narrows one illustrative comprehension in [Flow](flow.md) for the first compiler. No implicit try, retries or discarded errors.

| Fragment | Outcome |
|---|---|
| `let ignored = save(user)` followed by () | Reject at scope exit |
| `let r = save(user)` then direct return of r from a matching Result body | Accept |
| Handle r only in one arm of an unrelated if | Reject on the other returning path |
| `match save(user) { Ok(_) => (), Err(reason) => report(reason) }` | Accept if report returns Unit |
| `let x = (raw |> parse())?` | Accept in a matching fallible body |

## 5. Patterns and termination of checking

Type patterns against the scrutinee, then check usefulness and exhaustiveness with a constructor matrix. Split Bool, variants, tuple fields, lists into empty and nonempty, and integer intervals at relevant endpoints. Analyze nested constructors in context. Ignore guarded arms for coverage. Require a fallback for general binary patterns and open domains. Allow a wildcard to ignore an entire unrelated payload, but once a closed variant is inspected in a branch require every constructor there. Reject unreachable arms and refutable let bindings. Cap matrix expansion with a diagnostic requesting a simpler match, never assume coverage on exhaustion.

A pure guard that faults should cause a fault. Erlang guards restrict which operations are permitted and can treat failure as an unsuccessful guard. Lower Ternlo guard evaluation to ordinary branching after a successful pattern match when necessary. A false result continues to the next arm. A thrown fault cannot silently select another arm. See [Erlang guard semantics](https://www.erlang.org/doc/system/expressions.html#guard-sequences).

## 6. Resource lifetimes

Assign each using binding a fresh scope identity. Reject the identity in the block result, an outer capture, any message, spawned task, retained callback or longer-lived storage. Propagate scope identities through type substitution and data constructors. Initially allow lending only to compiler-known nonescaping operations. User-defined borrowing can follow when function summaries are checked across modules.

Require release to use the same error type as acquisition for initial standard leases. An approved pure mapping constructor on acquisition also maps release errors. Reject ambiguous mappings. Lower release before all exits, preserve primary errors and release in reverse order. A monitored owner is the fallback when the process is killed. See [resource rules](values.md).
