namespace Protocol

-- Counter protocol. A reference names one incarnation, not a moving name.
structure Ref where
  slot : Nat
  generation : Nat

structure Actor where
  slot : Nat
  generation : Nat
  running : Bool

def Live (r : Ref) (a : Actor) : Prop :=
  r.slot = a.slot ∧ r.generation = a.generation ∧ a.running = true

inductive Payload where
  | number (n : Int)
  | flag (b : Bool)

inductive Tag where
  | add
  | read
  | foreign

inductive Mode where
  | cast
  | ask (request : Nat)

structure Message where
  mode : Mode
  tag : Tag
  args : List Payload

structure Envelope where
  target : Ref
  message : Message

inductive Checked : Message → Prop where
  | add : Checked ⟨.cast, .add, [.number n]⟩
  | read : Checked ⟨.ask req, .read, []⟩

inductive Valid (a : Actor) : List Envelope → Prop where
  | nil : Valid a []
  | cons : Live r a → Checked m → Valid a q → Valid a (⟨r,m⟩ :: q)

theorem enqueue {r a q m} (before : Valid a q) (typed : Checked m) (live : Live r a) :
    Valid a (q ++ [Envelope.mk r m]) := by
  induction before with
  | nil => exact .cons live typed .nil
  | cons l h _ ih => exact .cons l h ih

theorem stale {r : Ref} {a : Actor} (old : r.generation ≠ a.generation) : ¬ Live r a :=
  fun live => old live.2.1

inductive Outcome where
  | next
  | reply (request : Nat) (value : Payload)
  | timeout (request : Nat)

-- The handler consumes a decoded operation. A deadline may expire before dispatch.
inductive Receive : Int → Message → Int → Outcome → Prop where
  | add : Receive n ⟨mode, .add, [.number x]⟩ (n + x) .next
  | read : Receive n ⟨.ask req, .read, args⟩ n (.reply req (.number n))
  | expired : Receive n ⟨.ask req, tag, args⟩ n (.timeout req)

inductive Correct : Message → Outcome → Prop where
  | cast : Correct ⟨.cast, .add, [.number x]⟩ .next
  | read : Correct ⟨.ask req, .read, []⟩ (.reply req (.number n))
  | expired : Correct ⟨.ask req, .read, []⟩ (.timeout req)

theorem receiveTyped {a e rest n next out} (h : Valid a (e :: rest))
    (step : Receive n e.message next out) : Valid a rest ∧ Correct e.message out := by
  cases h with
  | cons _ typed tail =>
    refine ⟨tail, ?_⟩
    cases typed
    · cases step; exact .cast
    · cases step with
      | read => exact .read
      | expired => exact .expired

theorem dispatch {m} (h : Checked m) (n : Int) : ∃ next out, Receive n m next out := by
  cases h with
  | add => exact ⟨_, _, .add⟩
  | read => exact ⟨_, _, .read⟩

end Protocol

namespace History

-- The stream and reducer are fixed for one replay. Positions count committed rows.
inductive Chain {E : Type} : Nat → List (Nat × E) → Nat → Prop where
  | nil : Chain pos [] pos
  | cons : Chain (pos + 1) tail stop → Chain pos ((pos + 1, event) :: tail) stop

variable {S E : Type}

def fold (step : S → E → S) : S → List (Nat × E) → S
  | s, [] => s
  | s, (_, e) :: xs => fold step (step s e) xs

def consume (step : S → E → S) : Nat → S → List (Nat × E) → Option (Nat × S)
  | pos, s, [] => some (pos, s)
  | pos, s, (n, e) :: xs =>
    if n = pos + 1 then consume step n (step s e) xs else none

def Aligned (interval pos : Nat) : Prop :=
  interval > 0 ∧ pos > 0 ∧ pos % interval = 0

instance (interval pos : Nat) : Decidable (Aligned interval pos) := by
  unfold Aligned
  infer_instance

def finish (head : Nat) (result : Option (Nat × S)) : Option S :=
  match result with
  | none => none
  | some (n, s) => if n = head then some s else none

def recover (step : S → E → S) (initial : S) (interval : Nat)
    (base : Option (Nat × S)) (rows : List (Nat × E)) (head : Nat) : Option S :=
  match base with
  | none => finish head (consume step 0 initial rows)
  | some (pos, s) =>
    if Aligned interval pos then finish head (consume step pos s rows) else none

theorem contiguous (step : S → E → S) {start stop : Nat} {xs : List (Nat × E)}
    (h : Chain start xs stop) (s : S) :
    consume step start s xs = some (stop, fold step s xs) := by
  induction h generalizing s with
  | nil => rfl
  | cons _ ih =>
    unfold consume fold
    rw [ite_eq_left rfl]
    exact ih _

theorem appendChain {start pos stop : Nat} {xs ys : List (Nat × E)}
    (a : Chain start xs pos) (b : Chain pos ys stop) : Chain start (xs ++ ys) stop := by
  induction a with
  | nil => exact b
  | cons _ ih => exact .cons (ih b)

theorem splitFold (step : S → E → S) (s : S) (xs ys : List (Nat × E)) :
    fold step s (xs ++ ys) = fold step (fold step s xs) ys := by
  induction xs generalizing s with
  | nil => rfl
  | cons pair _ ih => cases pair; exact ih _

theorem resume (step : S → E → S) (initial : S)
    {preRows postRows : List (Nat × E)} {interval pos head : Nat} {snap : S}
    (before : Chain 0 preRows pos) (after : Chain pos postRows head)
    (valid : snap = fold step initial preRows) (aligned : Aligned interval pos) :
    recover step initial interval (some (pos, snap)) postRows head =
      recover step initial interval none (preRows ++ postRows) head := by
  dsimp only [recover]
  rw [ite_eq_left aligned, contiguous step after, contiguous step (appendChain before after),
      valid, splitFold]

theorem cold (step : S → E → S) (initial : S)
    {rows : List (Nat × E)} {head : Nat} (interval : Nat) (h : Chain 0 rows head) :
    recover step initial interval none rows head = some (fold step initial rows) := by
  dsimp only [recover]
  rw [contiguous step h]
  dsimp only [finish]
  rw [ite_eq_left rfl]

end History
