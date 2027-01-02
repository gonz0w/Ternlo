namespace Safety

inductive Boxed where
  | empty
  | full (bit : Bool)
  deriving BEq

inductive Pat where
  | any
  | empty
  | full
  | exact (bit : Bool)

inductive Ty where
  | bit
  | box
  | arrow (arg result : Ty)

-- Operands are local indices. A bind evaluates a non-atomic argument first.
inductive Term where
  | bit (b : Bool)
  | empty
  | full (i : Nat)
  | var (i : Nat)
  | lam (body : Term)
  | app (fn arg : Nat)
  | bind (rhs body : Term)
  | branch (i : Nat) (rows : List (Pat × Term))

def accepts : Pat → Boxed → Bool
  | .any, _ => true
  | .empty, .empty => true
  | .full, .full _ => true
  | .exact a, .full b => a == b
  | .empty, .full _ | .full, .empty | .exact _, .empty => false

def selectArm (v : Boxed) : List (Pat × Term) → Option Term
  | [] => none
  | (p, body) :: rest => if accepts p v then some body else selectArm v rest

-- Exhaust the three inhabitants of Boxed. Return a replayable counterexample.
def missing (rows : List (Pat × Term)) : Option Boxed :=
  match selectArm .empty rows with
  | none => some .empty
  | some _ =>
    match selectArm (.full false) rows with
    | none => some (.full false)
    | some _ =>
      match selectArm (.full true) rows with
      | none => some (.full true)
      | some _ => none

theorem covered {rows} (h : missing rows = none) (v : Boxed) :
    ∃ body, selectArm v rows = some body := by
  unfold missing at h
  split at h <;> try contradiction
  split at h <;> try contradiction
  split at h <;> try contradiction
  cases v with
  | empty => exact ⟨_, by assumption⟩
  | full b => cases b <;> exact ⟨_, by assumption⟩

theorem uncovered {rows v} (h : missing rows = some v) : selectArm v rows = none := by
  unfold missing at h
  split at h
  · cases h; assumption
  split at h
  · cases h; assumption
  split at h
  · cases h; assumption
  contradiction

def get {α : Type} : List α → Nat → Option α
  | [], _ => none
  | x :: _, 0 => some x
  | _ :: xs, i+1 => get xs i

abbrev Context := List Ty

inductive Typed : Context → Term → Ty → Prop where
  | bit : Typed g (.bit b) .bit
  | empty : Typed g .empty .box
  | full : get g i = some .bit → Typed g (.full i) .box
  | var : get g i = some t → Typed g (.var i) t
  | lam : Typed (a :: g) body b → Typed g (.lam body) (.arrow a b)
  | app : get g f = some (.arrow a b) → get g i = some a → Typed g (.app f i) b
  | bind : Typed g rhs a → Typed (a :: g) body b → Typed g (.bind rhs body) b
  | branch : get g i = some .box → missing rows = none →
      (∀ p body, (p, body) ∈ rows → Typed g body t) → Typed g (.branch i rows) t

inductive Val where
  | bit (b : Bool)
  | box (v : Boxed)
  | closure (body : Term) (saved : List Val)

abbrev Env := List Val

mutual
  inductive Has : Val → Ty → Prop where
    | bit : Has (.bit b) .bit
    | box : Has (.box v) .box
    | closure : Fits e g → Typed (a :: g) body b → Has (.closure body e) (.arrow a b)
  inductive Fits : Env → Context → Prop where
    | nil : Fits [] []
    | cons : Has v t → Fits e g → Fits (v :: e) (t :: g)
end

theorem lookup {e g i t} (env : Fits e g) (atIndex : get g i = some t) :
    ∃ v, get e i = some v ∧ Has v t := by
  induction i generalizing e g with
  | zero =>
    cases env with
    | nil => contradiction
    | cons hv _ => cases atIndex; exact ⟨_, rfl, hv⟩
  | succ _ ih =>
    cases env with
    | nil => contradiction
    | cons _ tail => exact ih tail atIndex

abbrev Stack := List (Term × Env)

inductive State where
  | eval (term : Term) (env : Env) (stack : Stack)
  | ret (value : Val) (stack : Stack)

inductive Step : State → State → Prop where
  | bit : Step (.eval (.bit b) e k) (.ret (.bit b) k)
  | empty : Step (.eval .empty e k) (.ret (.box .empty) k)
  | full : get e i = some (.bit b) → Step (.eval (.full i) e k) (.ret (.box (.full b)) k)
  | var : get e i = some v → Step (.eval (.var i) e k) (.ret v k)
  | lam : Step (.eval (.lam body) e k) (.ret (.closure body e) k)
  | app : get e f = some (.closure body saved) → get e i = some v →
      Step (.eval (.app f i) e k) (.eval body (v :: saved) k)
  | bind : Step (.eval (.bind rhs body) e k) (.eval rhs e ((body, e) :: k))
  | resume : Step (.ret v ((body, e) :: k)) (.eval body (v :: e) k)
  | branch : get e i = some (.box v) → selectArm v rows = some body →
      Step (.eval (.branch i rows) e k) (.eval body e k)

inductive Final : State → Prop where
  | done : Final (.ret v [])

inductive Cont : Stack → Ty → Ty → Prop where
  | nil : Cont [] t t
  | cons : Fits e g → Typed (a :: g) body b → Cont k b t → Cont ((body,e) :: k) a t

inductive Safe : State → Ty → Prop where
  | eval : Fits e g → Typed g term a → Cont k a t → Safe (.eval term e k) t
  | ret : Has v a → Cont k a t → Safe (.ret v k) t

theorem progress {s t} (h : Safe s t) : Final s ∨ ∃ s', Step s s' := by
  cases h with
  | ret _ stack =>
    cases stack with
    | nil => exact .inl .done
    | cons => exact .inr ⟨_, .resume⟩
  | eval env expr _ =>
    right
    cases expr with
    | bit => exact ⟨_, .bit⟩
    | empty => exact ⟨_, .empty⟩
    | full i =>
      obtain ⟨_, found, hv⟩ := lookup env i
      cases hv
      exact ⟨_, .full found⟩
    | var i =>
      obtain ⟨_, found, _⟩ := lookup env i
      exact ⟨_, .var found⟩
    | lam => exact ⟨_, .lam⟩
    | app f i =>
      obtain ⟨_, fnEq, hf⟩ := lookup env f
      obtain ⟨_, argEq, _⟩ := lookup env i
      cases hf
      exact ⟨_, .app fnEq argEq⟩
    | bind => exact ⟨_, .bind⟩
    | branch i all _ =>
      obtain ⟨_, found, hv⟩ := lookup env i
      cases hv with
      | box =>
        obtain ⟨_, arm⟩ := covered all _
        exact ⟨_, .branch found arm⟩

theorem selected {v rows body} (h : selectArm v rows = some body) :
    ∃ p, (p, body) ∈ rows ∧ accepts p v = true := by
  induction rows with
  | nil => contradiction
  | cons pair rest ih =>
    cases pair with
    | mk p b =>
      unfold selectArm at h
      split at h
      · cases h; exact ⟨p, .head _, by assumption⟩
      · obtain ⟨q, mem, ok⟩ := ih h
        exact ⟨q, .tail _ mem, ok⟩

theorem matching {rows} (h : missing rows = none) (v : Boxed) :
    ∃ p body, (p, body) ∈ rows ∧ accepts p v = true ∧ selectArm v rows = some body := by
  obtain ⟨body, arm⟩ := covered h v
  obtain ⟨p, mem, ok⟩ := selected arm
  exact ⟨p, body, mem, ok, arm⟩

theorem fetched {e g i t v} (env : Fits e g) (ht : get g i = some t)
    (hv : get e i = some v) : Has v t := by
  obtain ⟨_, found, typed⟩ := lookup env ht
  exact Option.some.inj (found.symm.trans hv) ▸ typed

theorem preservation {s s' t} (h : Safe s t) (step : Step s s') : Safe s' t := by
  cases h with
  | ret hv stack =>
    cases step
    cases stack with
    | cons env body tail => exact .eval (.cons hv env) body tail
  | eval env expr stack =>
    cases step with
    | bit => cases expr; exact .ret .bit stack
    | empty => cases expr; exact .ret .box stack
    | full => cases expr; exact .ret .box stack
    | var found =>
      cases expr with
      | var i => exact .ret (fetched env i found) stack
    | lam =>
      cases expr with
      | lam body => exact .ret (.closure env body) stack
    | app fnEq argEq =>
      cases expr with
      | app f i =>
        cases fetched env f fnEq with
        | closure saved body => exact .eval (.cons (fetched env i argEq) saved) body stack
    | bind =>
      cases expr with
      | bind rhs body => exact .eval env rhs (.cons env body stack)
    | branch _ arm =>
      cases expr with
      | branch _ _ typed =>
        obtain ⟨_, mem, _⟩ := selected arm
        exact .eval env (typed _ _ mem) stack

end Safety
