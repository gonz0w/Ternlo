import Actors
open Protocol in
example {r a q m} : Valid a q → Checked m → Live r a →
    Valid a (q ++ [Envelope.mk r m]) := enqueue

open Protocol in
example {a e rest n next out} : Valid a (e :: rest) → Receive n e.message next out →
    Valid a rest ∧ Correct e.message out := receiveTyped

open Protocol in
example {r : Ref} {a : Actor} (old : r.generation ≠ a.generation) : ¬ Live r a := stale old

open History in
example {S E : Type} (step : S → E → S) {start stop : Nat} {xs : List (Nat × E)}
    (h : Chain start xs stop) (s : S) :
    consume step start s xs = some (stop, fold step s xs) := contiguous step h s

open History in
example {S E : Type} (step : S → E → S) (initial : S)
    {preRows postRows : List (Nat × E)} {interval pos head : Nat} {snap : S}
    (before : Chain 0 preRows pos) (after : Chain pos postRows head)
    (valid : snap = fold step initial preRows) (aligned : Aligned interval pos) :
    recover step initial interval (some (pos, snap)) postRows head =
      recover step initial interval none (preRows ++ postRows) head := by
  exact resume step initial before after valid aligned

open Protocol in
example {m} (h : Checked m) (n : Int) : ∃ next out, Receive n m next out :=
  dispatch h n

open History in
example {S E : Type} (step : S → E → S) (initial : S)
    {rows : List (Nat × E)} {head : Nat} (interval : Nat) (h : Chain 0 rows head) :
    recover step initial interval none rows head = some (fold step initial rows) :=
  cold step initial interval h
