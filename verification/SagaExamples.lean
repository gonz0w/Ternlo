import Saga

open Saga

def seven (_ : Nat) := 7
def fresh (_ : Nat) := Phase.fresh
def reserved := put fresh 1 Phase.crediting
def refused := put reserved 1 Phase.refunding

theorem holdSeven : Journal seven ⟨293, 7, reserved⟩ (fun _ => 0) :=
  .append .empty (.debit (units := seven) (a := 293) (h := 0) (p := fresh) (k := 1) rfl)

example : Journal seven ⟨300, 0, put reserved 1 .done⟩ (put (fun _ => 0) 1 1) :=
  .append holdSeven (.credit (a := 293) (h := 0) (k := 1) rfl)

example : Journal seven ⟨300, 0, put refused 1 .compensated⟩ (fun _ => 0) :=
  .append (.append holdSeven (.refuse (k := 1) rfl)) (.refund (a := 293) (h := 0) (k := 1) rfl)

example {b n} (twice : n 1 = 2) : ¬ Journal seven b n := by
  intro j
  have h := once j 1
  rw [twice] at h
  exact (by decide : ¬ 2 ≤ 1) h
