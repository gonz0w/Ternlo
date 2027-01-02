namespace Results

inductive Shape where
  | tuple
  | record
  | arguments

inductive Payload where
  | plain
  | job (id : Nat)
  | pair (kind : Shape) (left right : Payload)

abbrev Stack := List Payload

def Carries (id : Nat) : Payload → Prop
  | .plain => False
  | .job n => id = n
  | .pair _ a b => Carries id a ∨ Carries id b

def Contains (id : Nat) : Stack → Prop
  | [] => False
  | x :: xs => Carries id x ∨ Contains id xs

inductive Clean : Stack → Prop where
  | nil : Clean []
  | cons : (∀ id, ¬ Carries id x) → Clean xs → Clean (x :: xs)

theorem absent {s} (h : Clean s) (id : Nat) : ¬ Contains id s := by
  induction h with
  | nil => exact fun h => h
  | cons empty _ ih => exact fun h => Or.elim h (empty id) ih

-- A sink is a checked recipient. A match on an aggregate must first unpack it.
inductive Sink where
  | caller
  | callee

-- Bindings and intermediate operands share a stack. Branches include their
-- continuations, so a common suffix must check on both incoming paths.
inductive Flow where
  | finish
  | plain (next : Flow)
  | push (id : Nat) (next : Flow)
  | pack (kind : Shape) (next : Flow)
  | unpack (next : Flow)
  | swap (next : Flow)
  | ignore (next : Flow)
  | send (to : Sink) (next : Flow)
  | handle (next : Flow)
  | propagate (next : Flow)
  | branch (yes no : Flow)

inductive Checked : Flow → Stack → Prop where
  | finish : Checked .finish []
  | plain : Checked k (.plain :: s) → Checked (.plain k) s
  | push : Checked k (.job n :: s) → Checked (.push n k) s
  | pack : Checked k (.pair kind a b :: s) → Checked (.pack kind k) (b :: a :: s)
  | unpack : Checked k (a :: b :: s) → Checked (.unpack k) (.pair kind a b :: s)
  | swap : Checked k (b :: a :: s) → Checked (.swap k) (a :: b :: s)
  | ignore : (∀ id, ¬ Carries id x) → Checked k s → Checked (.ignore k) (x :: s)
  | send : Checked k s → Checked (.send to k) (x :: s)
  | handle : Checked k s → Checked (.handle k) (.job n :: s)
  | propagate : Clean s → Checked k s → Checked (.propagate k) (.job n :: s)
  | branch : Checked yes s → Checked no s → Checked (.branch yes no) s

inductive Exit where
  | normal
  | error

-- Runtime traces record created and settled payloads. Runtime can throw away
-- live values on ignore, finish or early return, independently of Checked.
inductive Runs : Flow → Stack → Exit → Stack → Stack → Prop where
  | finish : Runs .finish s .normal [] []
  | plain : Runs k (.plain :: s) e m d → Runs (.plain k) s e m d
  | push : Runs k (.job n :: s) e m d → Runs (.push n k) s e (.job n :: m) d
  | pack : Runs k (.pair kind a b :: s) e m d → Runs (.pack kind k) (b :: a :: s) e m d
  | unpack : Runs k (a :: b :: s) e m d → Runs (.unpack k) (.pair kind a b :: s) e m d
  | swap : Runs k (b :: a :: s) e m d → Runs (.swap k) (a :: b :: s) e m d
  | ignore : Runs k s e m d → Runs (.ignore k) (x :: s) e m d
  | send : Runs k s e m d → Runs (.send to k) (x :: s) e m (x :: d)
  | handle : Runs k s e m d → Runs (.handle k) (.job n :: s) e m (.job n :: d)
  | success : Runs k s e m d → Runs (.propagate k) (.job n :: s) e m (.job n :: d)
  | error : Runs (.propagate k) (.job n :: s) .error [] [.job n]
  | yes : Runs a s e m d → Runs (.branch a b) s e m d
  | no : Runs b s e m d → Runs (.branch a b) s e m d

theorem conserved {p s exit made settled} (ok : Checked p s) (run : Runs p s exit made settled)
    (id : Nat) : Contains id s ∨ Contains id made → Contains id settled := by
  induction run with
  | finish => cases ok; exact fun h => Or.elim h (fun x => x) (fun x => x)
  | plain _ ih =>
    cases ok with
    | plain h => exact fun x => ih h (x.imp_left Or.inr)
  | push _ ih =>
    cases ok with
    | push h =>
      intro x
      apply ih h
      rcases x with old | (newJob | later)
      · exact .inl (.inr old)
      · exact .inl (.inl newJob)
      · exact .inr later
  | pack _ ih =>
    cases ok with
    | pack h =>
      intro x
      apply ih h
      rcases x with (b | a | rest) | later
      · exact .inl (.inl (.inr b))
      · exact .inl (.inl (.inl a))
      · exact .inl (.inr rest)
      · exact .inr later
  | unpack _ ih =>
    cases ok with
    | unpack h =>
      intro x
      apply ih h
      rcases x with ((a | b) | rest) | later
      · exact .inl (.inl a)
      · exact .inl (.inr (.inl b))
      · exact .inl (.inr (.inr rest))
      · exact .inr later
  | swap _ ih =>
    cases ok with
    | swap h =>
      intro x
      apply ih h
      rcases x with (a | b | rest) | later
      · exact .inl (.inr (.inl a))
      · exact .inl (.inl b)
      · exact .inl (.inr (.inr rest))
      · exact .inr later
  | ignore _ ih =>
    cases ok with
    | ignore clear h =>
      rintro ((bad | rest) | later)
      · exact False.elim (clear id bad)
      · exact ih h (.inl rest)
      · exact ih h (.inr later)
  | send _ ih | handle _ ih | success _ ih =>
    cases ok <;> rename_i h <;>
      rintro ((now | rest) | later)
    all_goals first | exact Or.inl now | exact Or.inr (ih h (.inl rest)) | exact Or.inr (ih h (.inr later))
  | error =>
    cases ok with
    | propagate clean _ =>
      rintro ((now | rest) | later)
      · exact Or.inl now
      · exact False.elim (absent clean id rest)
      · exact False.elim later
  | yes _ ih => cases ok with | branch a _ => exact ih a
  | no _ ih => cases ok with | branch _ b => exact ih b

end Results

namespace Authority

inductive Scope where
  | output
  | verify
  | supervise
  deriving DecidableEq

structure Grant where
  id : Nat
  scope : Scope

structure Host where
  issued : List Grant
  live : Grant → Bool

structure Event where
  grant : Grant
  scope : Scope

inductive Effect where
  | pure
  | effectful

-- Bodies of imported calls are linked here. Their checked summaries must
-- agree with their implementations. Forwarding passes only the selected grant.
inductive Code where
  | value
  | use (scope : Scope)
  | seq (first second : Code)
  | call (summary : Effect) (body : Code)
  | forward (g : Grant) (body : Code)

inductive Checks : Effect → Code → Prop where
  | value : Checks mode .value
  | use : Checks .effectful (.use scope)
  | seq : Checks mode a → Checks mode b → Checks mode (.seq a b)
  | call : Checks mode body → Checks mode (.call mode body)
  | pureCall : Checks .pure body → Checks .effectful (.call .pure body)
  | forward : Checks mode body → Checks mode (.forward g body)

-- Each derivation picks one observable protected event. Admission uses
-- the live host snapshot at that event. It never consults the effect summary.
inductive Emits (host : Host) : List Grant → Code → Event → Prop where
  | use : g ∈ env → g.scope = scope → host.live g = true →
      Emits host env (.use scope) ⟨g, scope⟩
  | left : Emits host env a ev → Emits host env (.seq a b) ev
  | right : Emits host env b ev → Emits host env (.seq a b) ev
  | call : Emits host env body ev → Emits host env (.call summary body) ev
  | forward : g ∈ env → Emits host [g] body ev → Emits host env (.forward g body) ev

def Derived (host : Host) (env : List Grant) : Prop :=
  ∀ g, g ∈ env → g ∈ host.issued

theorem pureSilent {p env host event} (ok : Checks .pure p) (out : Emits host env p event) :
    False := by
  induction out with
  | use => cases ok
  | left _ ih => cases ok with | seq a _ => exact ih a
  | right _ ih => cases ok with | seq _ b => exact ih b
  | call _ ih => cases ok with | call body => exact ih body
  | forward _ _ ih => cases ok with | forward body => exact ih body

theorem authorized {p env host event} (origin : Derived host env) (out : Emits host env p event) :
    event.grant ∈ host.issued ∧ event.grant.scope = event.scope ∧
    host.live event.grant = true := by
  induction out with
  | use present scope live => exact ⟨origin _ present, scope, live⟩
  | left _ ih | right _ ih | call _ ih => exact ih origin
  | forward present _ ih =>
    apply ih
    intro g member
    cases member with
    | head => exact origin _ present
    | tail _ rest => cases rest

end Authority
