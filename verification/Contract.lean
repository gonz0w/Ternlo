import Core
open Ternlo

example {fuel s o} : run fuel s = some o → Finishes s o := sound
example {s o} : Finishes s o → ∃ fuel, run fuel s = some o := complete
