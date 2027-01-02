import Lowering
open Lowering

def prim : Primitive
  | .delta, a, b => .value (a - b)
  | .checked, a, b => if a < 0 then .rejected else .value (a - b)
  | .quotient, a, b => if b == 0 then .fault else .value (a.tdiv b)

def probe : Expr :=
  .letIn 1 (.call .delta (.localRef 0) (.lit 1))
    (.call .delta (.call .checked (.localRef 1) (.lit 2))
      (.call .delta (.call .quotient (.lit 100) (.localRef 0)) (.localRef 1)))

def showEvent (e : Event) : String :=
  let name := match e.1 with
    | .delta => "delta"
    | .checked => "guard_value"
    | .quotient => "/"
  s!"{name}({e.2.1},{e.2.2})"

def render (x : Int) : String :=
  let (r,t) := source prim (write (fun _ => 0) 0 x) probe
  let out := match r with
    | .value n => toString n
    | .rejected => "Rejected"
    | .fault => "badarith"
  s!"{x}:{out}:" ++ String.intercalate ";" (t.map showEvent)

#eval IO.println (String.intercalate "\n" ([-1, 0, 1, 3, 8].map render))

def zero : Frame := ⟨fun _ => 0, 10, 20⟩

example : (finish (eval prim zero (emit (lower probe)))).1 = .error := by rfl
example : (finish (eval prim zero (emit (lower (.call .quotient (.lit 100) (.lit 0)))))).1 =
    .fault := by rfl

-- A minimal argument-order control. Swapping the two evaluations can leave
-- the final value unchanged, but it reverses the first two events.
def orderControl : Expr :=
  .call .delta (.call .delta (.lit 0) (.lit 0)) (.call .delta (.lit 0) (.lit 1))

example : source prim zero.locals orderControl =
    (.value 1, [(.delta, 0, 0), (.delta, 0, 1), (.delta, 0, -1)]) := by rfl
