namespace Ternlo

inductive Expr where
  | lit (n : Int)
  | var (index : Nat)
  | add (left right : Expr)
  | div (left right : Expr)
  | bind (value body : Expr)
  | positive (test yes no : Expr)

abbrev Env := List Int

inductive Outcome where
  | value (n : Int)
  | zeroDivisor
  | unbound
  deriving BEq, Repr

abbrev Observation := Outcome × List Int

inductive Op where
  | add
  | div

inductive Frame where
  | left (op : Op) (right : Expr) (env : Env)
  | right (op : Op) (lhs : Int)
  | bind (body : Expr) (env : Env)
  | branch (yes no : Expr) (env : Env)

inductive State where
  | eval (expr : Expr) (env : Env) (stack : List Frame) (trace : List Int)
  | ret (v : Int) (stack : List Frame) (trace : List Int)
  | done (obs : Observation)

def start (env : Env) (expr : Expr) := State.eval expr env [] []

def lookup : Env → Nat → Option Int
  | [], _ => none
  | n :: _, 0 => some n
  | _ :: tail, i + 1 => lookup tail i

-- Leaf reads are observable only in the model. Frames restore lexical scope.
def advance : State → State
  | .eval (.lit n) _ k t => .ret n k (t ++ [n])
  | .eval (.var i) e k t =>
    match lookup e i with
    | some n => .ret n k (t ++ [n])
    | none => .done (.unbound, t)
  | .eval (.add a b) e k t => .eval a e (.left .add b e :: k) t
  | .eval (.div a b) e k t => .eval a e (.left .div b e :: k) t
  | .eval (.bind a b) e k t => .eval a e (.bind b e :: k) t
  | .eval (.positive a b c) e k t => .eval a e (.branch b c e :: k) t
  | .ret n [] t => .done (.value n, t)
  | .ret n (.left op b e :: k) t => .eval b e (.right op n :: k) t
  | .ret n (.right .add a :: k) t => .ret (a + n) k t
  | .ret n (.right .div a :: k) t =>
    if n = 0 then .done (.zeroDivisor, t) else .ret (Int.tdiv a n) k t
  | .ret n (.bind body e :: k) t => .eval body (n :: e) k t
  | .ret n (.branch b c e :: k) t => .eval (if n > 0 then b else c) e k t
  | .done o => .done o

-- Terminal observations require no additional fuel.
def run : Nat → State → Option Observation
  | 0 => fun s => match s with
    | .done o => some o
    | .eval .. | .ret .. => none
  | fuel + 1 => fun s => match s with
    | .done o => some o
    | .eval .. | .ret .. => run fuel (advance s)

termination_by structural fuel => fuel
inductive Step : State → State → Prop where
  | evaluate (a e k t) : Step (.eval a e k t) (advance (.eval a e k t))
  | resume (v k t) : Step (.ret v k t) (advance (.ret v k t))

inductive Finishes : State → Observation → Prop where
  | done (o) : Finishes (.done o) o
  | more {s s' o} : Step s s' → Finishes s' o → Finishes s o

theorem sound {fuel s o} (h : run fuel s = some o) : Finishes s o := by
  induction fuel generalizing s with
  | zero =>
    cases s with
    | eval | ret => contradiction
    | done v =>
      have eq : v = o := Option.some.inj h
      exact eq ▸ Finishes.done v
  | succ n ih =>
    cases s with
    | done v =>
      have eq : v = o := Option.some.inj h
      exact eq ▸ Finishes.done v
    | eval a e k t => exact .more (.evaluate a e k t) (ih h)
    | ret v k t => exact .more (.resume v k t) (ih h)

theorem complete {s o} (h : Finishes s o) : ∃ fuel, run fuel s = some o := by
  induction h with
  | done => exact ⟨0, rfl⟩
  | more step _ ih =>
    obtain ⟨n, hn⟩ := ih
    refine ⟨n + 1, ?_⟩
    cases step <;> exact hn

end Ternlo
