import Transfers

open Results in
example {p s exit made settled} (ok : Checked p s) (run : Runs p s exit made settled)
    (id : Nat) : Contains id s ∨ Contains id made → Contains id settled :=
  conserved ok run id

open Authority in
example {p env host event} : Checks .pure p → Emits host env p event → False := pureSilent

open Authority in
example {p env host event} : Derived host env → Emits host env p event →
    event.grant ∈ host.issued ∧ event.grant.scope = event.scope ∧
    host.live event.grant = true := authorized
