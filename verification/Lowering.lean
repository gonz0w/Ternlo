namespace Lowering

-- Resolved Int expressions. Checked calls include the caller's '?'.
inductive Op where
  | delta | checked | quotient

inductive Exit where
  | value (n : Int)
  | rejected
  | fault

abbrev Event := Op × Int × Int
abbrev Obs := Exit × List Event
abbrev Env := Nat → Int

def write (ρ : Env) (key : Nat) (v : Int) : Env :=
  fun i => if i = key then v else ρ i

def next (obs : Obs) (k : Int → Obs) : Obs :=
  match obs with
  | (.value n, t) => let (r, u) := k n; (r, t ++ u)
  | (.rejected, t) => (.rejected, t)
  | (.fault, t) => (.fault, t)

theorem nextEq {a b : Obs} {f g : Int → Obs} (h : a = b)
    (k : ∀ v, f v = g v) : next a f = next b g := by
  subst b
  obtain ⟨r,t⟩ := a
  cases r with
  | value v => dsimp [next]; rw [k v]
  | rejected | fault => rfl

inductive Expr where
  | lit (n : Int)
  | localRef (key : Nat)
  | letIn (key : Nat) (rhs body : Expr)
  | call (op : Op) (a b : Expr)

abbrev Primitive := Op → Int → Int → Exit

def invoke (p : Primitive) (op : Op) (a b : Int) : Obs :=
  (p op a b, [(op,a,b)])

def source (p : Primitive) (ρ : Env) : Expr → Obs
  | .lit n => (.value n, [])
  | .localRef k => (.value (ρ k), [])
  | .letIn k a b => next (source p ρ a) fun v => source p (write ρ k v) b
  | .call op a b => next (source p ρ a) fun x =>
      next (source p ρ b) fun y => invoke p op x y

-- A structured block reserves two scoped temporary slots. Nested blocks
-- can reuse these names because evaluating a RHS cannot change its caller.
inductive IR where
  | constant (n : Int)
  | read (key : Nat)
  | bind (key : Nat) (rhs body : IR)
  | left (rhs body : IR)
  | right (rhs body : IR)
  | apply (op : Op)

def lower : Expr → IR
  | .lit n => .constant n
  | .localRef k => .read k
  | .letIn k a b => .bind k (lower a) (lower b)
  | .call op a b => .left (lower a) (.right (lower b) (.apply op))

def run (p : Primitive) (ρ : Env) (x y : Int) : IR → Obs
  | .constant n => (.value n, [])
  | .read k => (.value (ρ k), [])
  | .bind k a b => next (run p ρ x y a) fun v => run p (write ρ k v) x y b
  | .left a b => next (run p ρ x y a) fun v => run p ρ v y b
  | .right a b => next (run p ρ x y a) fun v => run p ρ x v b
  | .apply op => invoke p op x y

theorem simulation (p : Primitive) (e : Expr) (ρ : Env) (x y : Int) :
    run p ρ x y (lower e) = source p ρ e := by
  induction e generalizing ρ x y with
  | lit | localRef => rfl
  | letIn k a b ha hb =>
    exact nextEq (ha ρ x y) fun v => hb (write ρ k v) x y
  | call op a b ha hb =>
    exact nextEq (ha ρ x y) fun v => nextEq (hb ρ v y) fun _ => rfl

-- Scoped fragment of Erlang abstract forms. A match is followed by the
-- remainder of its block. Variable names are abstracted up to fresh renaming.
inductive Slot where
  | permanent (key : Nat)
  | first | second

structure Frame where
  locals : Env
  first : Int
  second : Int

def assign (s : Frame) (v : Int) : Slot → Frame
  | .permanent k => { s with locals := write s.locals k v }
  | .first => { s with first := v }
  | .second => { s with second := v }

inductive Form where
  | integer (v : Int)
  | var (k : Nat)
  | matchThen (slot : Slot) (rhs rest : Form)
  | subtractCall
  | divOp
  | caseResult

def emit : IR → Form
  | .constant n => .integer n
  | .read k => .var k
  | .bind k a b => .matchThen (.permanent k) (emit a) (emit b)
  | .left a b => .matchThen .first (emit a) (emit b)
  | .right a b => .matchThen .second (emit a) (emit b)
  | .apply .delta => .subtractCall
  | .apply .checked => .caseResult
  | .apply .quotient => .divOp

inductive Signal where
  | normal (n : Int)
  | throwReturn
  | badarith

abbrev Trace := Signal × List Event

def signal : Exit → Signal
  | .value n => .normal n
  | .rejected => .throwReturn
  | .fault => .badarith

def encode (o : Obs) : Trace := (signal o.1, o.2)

def block (t : Trace) (k : Int → Trace) : Trace :=
  match t with
  | (.normal n, log) => let (r, u) := k n; (r, log ++ u)
  | (.throwReturn, log) => (.throwReturn, log)
  | (.badarith, log) => (.badarith, log)

-- Primitive contracts are shared. Only checked calls return a tagged Result.
inductive Reply where
  | ok (v : Int)
  | error
  | fault

def checkedReply : Exit → Reply
  | .value n => .ok n
  | .rejected => .error
  | .fault => .fault

def unwrap : Reply → Signal
  | .ok n => .normal n
  | .error => .throwReturn
  | .fault => .badarith

def eval (p : Primitive) (s : Frame) : Form → Trace
  | .integer v => (.normal v, [])
  | .var k => (.normal (s.locals k), [])
  | .matchThen slot a b => block (eval p s a) fun v => eval p (assign s v slot) b
  | .subtractCall => (signal (p .delta s.first s.second), [(.delta,s.first,s.second)])
  | .divOp => (signal (p .quotient s.first s.second), [(.quotient,s.first,s.second)])
  | .caseResult => (unwrap (checkedReply (p .checked s.first s.second)),
                    [(.checked,s.first,s.second)])

theorem blockEq {a : Trace} {b : Obs} {f : Int → Trace} {g : Int → Obs}
    (h : a = encode b) (k : ∀ v, f v = encode (g v)) :
    block a f = encode (next b g) := by
  subst a
  obtain ⟨r,t⟩ := b
  cases r with
  | value v => dsimp [encode, signal, block, next]; rw [k v]; cases g v; rfl
  | rejected | fault => rfl

theorem emission (p : Primitive) (i : IR) (s : Frame) :
    eval p s (emit i) = encode (run p s.locals s.first s.second i) := by
  induction i generalizing s with
  | constant | read => rfl
  | bind k a b ha hb => exact blockEq (ha s) fun v => hb (assign s v (.permanent k))
  | left a b ha hb => exact blockEq (ha s) fun v => hb (assign s v .first)
  | right a b ha hb => exact blockEq (ha s) fun v => hb (assign s v .second)
  | apply op =>
    cases op with
    | delta | quotient => rfl
    | checked =>
      dsimp [eval, emit, encode, run, invoke]
      cases p .checked s.first s.second <;> rfl

-- The named function catches only its private tag.
def finish (t : Trace) : Reply × List Event :=
  match t with
  | (.normal n, log) => (.ok n, log)
  | (.throwReturn, log) => (.error, log)
  | (.badarith, log) => (.fault, log)

theorem boundary (p : Primitive) (e : Expr) (s : Frame) :
    finish (eval p s (emit (lower e))) =
      (checkedReply (source p s.locals e).1, (source p s.locals e).2) := by
  rw [emission, simulation]
  cases source p s.locals e with
  | mk r t => cases r <;> rfl

end Lowering
