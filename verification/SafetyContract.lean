import Safety
open Safety

example {s t} : Safe s t → Final s ∨ ∃ s', Step s s' := progress
example {s s' t} : Safe s t → Step s s' → Safe s' t := preservation
example {rows : List (Pat × Term)} (h : missing rows = none) (v : Boxed) :
    ∃ body, selectArm v rows = some body := covered h v
example {rows : List (Pat × Term)} {v : Boxed} :
    missing rows = some v → selectArm v rows = none := uncovered
example {e g i t} : Fits e g → get g i = some t →
    ∃ v, get e i = some v ∧ Has v t := lookup
example {rows : List (Pat × Term)} (h : missing rows = none) (v : Boxed) :
    ∃ p body, (p, body) ∈ rows ∧ accepts p v = true ∧ selectArm v rows = some body :=
  matching h v
