import Safety
open Safety

def sparse : List (Pat × Term) := [(.empty, .bit true), (.exact false, .bit false)]
def total := (.exact true, Term.bit true) :: sparse
#guard missing total == none
#guard missing sparse == some (.full true)
example : selectArm (.full true) sparse = none := rfl
example : missing [(.any, Term.bit false)] = none := rfl
example : missing [(.empty, Term.bit true), (.full, .bit false)] = none := rfl

-- Replacing the function premise by a Bit premise admits this stuck application.
example : ¬ (Final (.eval (.app 0 0) [.bit true] []) ∨
    ∃ s, Step (.eval (.app 0 0) [.bit true] []) s) := by
  intro h
  rcases h with h | ⟨_, h⟩
  · cases h
  · cases h with
    | app f _ => cases f

inductive BadApp (g : Context) : Term → Ty → Prop where
  | app : get g f = some .bit → get g i = some .bit → BadApp g (.app f i) .bit

example : BadApp [.bit] (.app 0 0) .bit := .app rfl rfl
example : Fits [.bit true] [.bit] := .cons .bit .nil

def call : Term := .bind (.lam (.full 0)) (.bind (.bit true) (.app 1 0))
example : Typed [] call .box :=
  .bind (.lam (.full rfl)) (.bind .bit (.app rfl rfl))

-- Construct the complete path through both lexical bindings and the call.
inductive Reaches : State → State → Prop where
  | refl : Reaches s s
  | more : Step s u → Reaches u v → Reaches s v

example : Reaches (.eval call [] []) (.ret (.box (.full true)) []) :=
  .more .bind (.more .lam (.more .resume (.more .bind (.more .bit
    (.more .resume (.more (.app rfl rfl) (.more (.full rfl) .refl)))))))

example : Safe (.eval (.branch 0 total) [.box .empty] []) .bit := by
  apply Safe.eval (.cons .box .nil) _ .nil
  apply Typed.branch rfl rfl
  intro p body h
  unfold total sparse at h
  cases h with
  | head => exact .bit
  | tail _ h =>
    cases h with
    | head => exact .bit
    | tail _ h =>
      cases h with
      | head => exact .bit
      | tail _ h => cases h

example : Step (.eval (.branch 0 total) [.box (.full true)] []) (.eval (.bit true) [.box (.full true)] []) :=
  .branch rfl rfl

-- Emit every nonempty subset of the three disjoint patterns plus wildcard controls.
def matrices : List (List Pat) :=
  let atoms : List Pat := [.empty, .exact false, .exact true]
  let subsets := atoms.foldr (fun p xs => xs ++ xs.map (p :: ·)) [[]]
  subsets.drop 1 ++ [[.any], [.empty, .full]]

def patternText : Pat → String
  | .empty => "None"
  | .full => "Some(_)"
  | .any => "_"
  | .exact b => "Some(" ++ toString b ++ ")"

def renderCase (ps : List Pat) : String :=
  let rows := ps.map fun p => (p, Term.bit true)
  let outcome := match missing rows with
    | none => "ok"
    | some .empty => "None"
    | some (.full b) => "Some(" ++ toString b ++ ")"
  outcome ++ ":" ++ String.intercalate ";" (ps.map patternText)

#eval IO.println (String.intercalate "\n" (matrices.map renderCase))
