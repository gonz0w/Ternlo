import Actors

namespace Protocol

def counter : Actor := ⟨4, 2, true⟩
def current : Ref := ⟨4, 2⟩
def addSeven : Envelope := ⟨current, .mk .cast .add [.number 7]⟩
def ask : Envelope := ⟨current, .mk (.ask 9) .read []⟩

example : Valid counter [addSeven, ask] :=
  .cons ⟨rfl, rfl, rfl⟩ .add (.cons ⟨rfl, rfl, rfl⟩ .read .nil)
example : Receive 0 addSeven.message 7 .next := .add
example : Receive 7 ask.message 7 (.reply 9 (.number 7)) := .read
example : Receive 7 ask.message 7 (.timeout 9) := .expired
example : ¬ Live ⟨4, 1⟩ counter := stale (by decide)
example : ¬ Live current ⟨4, 2, false⟩ := fun h => Bool.noConfusion h.2.2
example : ¬ Checked ⟨.cast, .read, []⟩ := by intro h; cases h
example : ¬ Checked ⟨.cast, .add, [.flag true]⟩ := by intro h; cases h
example : ¬ Checked ⟨.ask 9, .read, [.number 1]⟩ := by intro h; cases h
example : ¬ Checked ⟨.cast, .foreign, []⟩ := by intro h; cases h
example : ¬ Correct ask.message (.reply 8 (.number 7)) := by intro h; cases h

end Protocol

namespace History

def digit (s e : Nat) := 10 * s + e
def first : List (Nat × Nat) := [(1, 1), (2, 2), (3, 3)]
def tailRows : List (Nat × Nat) := [(4, 4), (5, 5)]

example : recover digit 0 3 (some (3, 123)) tailRows 5 =
    recover digit 0 3 none (first ++ tailRows) 5 :=
  resume digit 0 (.cons (.cons (.cons .nil))) (.cons (.cons .nil)) rfl
    ⟨by decide, by decide, rfl⟩

#guard recover digit 0 3 none [] 0 == some 0
#guard recover digit 0 3 (some (3, 123)) [] 3 == some 123
#guard recover digit 0 3 (some (3, 123)) tailRows 5 == some 12345
#guard recover digit 0 3 (some (3, 123)) [(5, 5)] 5 == none
#guard recover digit 0 3 (some (3, 123)) [(4, 4), (4, 4)] 5 == none
#guard recover digit 0 3 (some (2, 12)) [(3, 3)] 3 == none
#guard recover digit 0 3 (some (3, 123)) [(4, 4)] 5 == none
-- Shape checks alone cannot authenticate checkpoint contents.
#guard recover digit 0 3 (some (3, 999)) tailRows 5 == some 99945

end History
