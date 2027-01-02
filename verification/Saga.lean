namespace Saga

-- Project all three depots onto totals. The quantity is fixed per key.
inductive Phase where
  | fresh | crediting | refunding | done | compensated | rejected

structure Book where
  available : Nat
  held : Nat
  receipt : Nat → Phase

def put {α : Type} (f : Nat → α) (k : Nat) (v : α) (i : Nat) :=
  if i = k then v else f i

-- One atomic journal decision. Stock and capacity policy select the branch.
-- The last index records the effective destination credit, if any.
inductive Commit (units : Nat → Nat) : Book → Book → Option Nat → Prop where
  | debit {p k a h} : p k = Phase.fresh →
      Commit units ⟨a + units k, h, p⟩ ⟨a, units k + h, put p k .crediting⟩ none
  | reject {p k a h} : p k = Phase.fresh →
      Commit units ⟨a, h, p⟩ ⟨a, h, put p k .rejected⟩ none
  | credit {p k a h} : p k = Phase.crediting →
      Commit units ⟨a, units k + h, p⟩ ⟨a + units k, h, put p k .done⟩ (some k)
  | refuse {p k a h} : p k = Phase.crediting →
      Commit units ⟨a, h, p⟩ ⟨a, h, put p k .refunding⟩ none
  | refund {p k a h} : p k = Phase.refunding →
      Commit units ⟨a, units k + h, p⟩ ⟨a + units k, h, put p k .compensated⟩ none

def count (n : Nat → Nat) : Option Nat → Nat → Nat
  | none => n
  | some k => put n k (n k + 1)

inductive Journal (units : Nat → Nat) : Book → (Nat → Nat) → Prop where
  | empty : Journal units ⟨300, 0, fun _ => .fresh⟩ (fun _ => 0)
  | append {b c n event} : Journal units b n → Commit units b c event →
      Journal units c (count n event)

variable {units : Nat → Nat} {b : Book} {n : Nat → Nat}

theorem conservation (j : Journal units b n) : b.available + b.held = 300 := by
  induction j with
  | empty => rfl
  | append _ step ih =>
    cases step with
    | debit _ => exact (Nat.add_assoc _ _ _).symm.trans ih
    | credit _ | refund _ => exact (Nat.add_assoc _ _ _).trans ih
    | reject _ | refuse _ => exact ih

def effects : Phase → Nat
  | .done => 1
  | .fresh | .crediting | .refunding | .compensated | .rejected => 0

theorem receipts (j : Journal units b n) (i : Nat) : n i = effects (b.receipt i) := by
  induction j with
  | empty => rfl
  | append _ step ih =>
    cases step <;> rename_i p k a h old _ <;>
      dsimp [count, put] <;> cases Decidable.em (i = k) with
      | inl same =>
        subst i
        dsimp at ih
        rw [old] at ih
        rw [ite_eq_left rfl] <;> try rw [ite_eq_left rfl]
        rw [ih]
        rfl
      | inr same =>
        rw [ite_eq_right same] <;> try rw [ite_eq_right same]
        exact ih

theorem once (j : Journal units b n) (k : Nat) : n k ≤ 1 := by
  rw [receipts j k]
  cases b.receipt k <;> decide

end Saga
