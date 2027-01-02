import Saga

open Saga
example {u b n} (j : Journal u b n) : b.available + b.held = 300 := conservation j
example {u b n} (j : Journal u b n) (key : Nat) : n key ≤ 1 := once j key
