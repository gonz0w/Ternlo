import Transfers
open Results

-- The second argument may exit before the recipient accepts the first.
example : ¬ Checked (.push 1 (.push 2 (.propagate (.handle .finish)))) [] := by
  intro h
  cases h with
  | push h => cases h with
    | push h => cases h with
      | propagate clean _ => exact absent clean 1 (.inl rfl)

-- The empty stack is safe on both paths through a possible error.
example : Checked (.push 2 (.propagate .finish)) [] := .push (.propagate .nil .finish)
example : Runs (.push 2 (.propagate .finish)) [] .error [.job 2] [.job 2] :=
  .push .error
example : Runs (.push 2 (.propagate .finish)) [] .normal [.job 2] [.job 2] :=
  .push (.success .finish)

-- An unchecked early exit really can abandon the first argument.
example : Runs (.push 1 (.push 2 (.propagate (.handle .finish)))) []
    .error [.job 1, .job 2] [.job 2] := .push (.push .error)

def nested : Flow :=
  .push 1 (.plain (.pack .record (.push 2 (.pack .tuple
    (.unpack (.unpack (.handle (.ignore (.send .caller .finish)))))))))

example : Checked nested [] :=
  .push (.plain (.pack (.push (.pack
    (.unpack (.unpack (.handle (.ignore (fun _ x => x) (.send .finish)))))))))

example : Runs nested [] .normal [.job 1, .job 2] [.job 1, .job 2] :=
  .push (.plain (.pack (.push (.pack
    (.unpack (.unpack (.handle (.ignore (.send .finish)))))))))

example : Checked (.branch (.send .callee .finish) (.send .caller .finish))
    [.pair .arguments (.job 1) (.job 2)] := .branch (.send .finish) (.send .finish)

example : ¬ Checked (.branch (.handle .finish) .finish) [.job 1] := by
  intro h
  cases h with | branch _ no => cases no

example (kind : Shape) : ¬ Checked (.ignore .finish) [.pair kind .plain (.job 1)] := by
  intro h
  cases h with | ignore empty _ => exact empty 1 (.inr rfl)

open Authority
def permit : Grant := ⟨7, .verify⟩
def active : Host := ⟨[permit], fun _ => true⟩
def expired : Host := ⟨[permit], fun _ => false⟩
def forwarded : Code := .call .effectful (.forward permit (.use .verify))
example : Checks .effectful forwarded := .call (.forward .use)
example : Emits active [permit] forwarded ⟨permit, .verify⟩ :=
  .call (.forward (.head _) (.use (.head _) rfl rfl))
example : Checks .pure (.seq .value (.call .pure .value)) := .seq .value (.call .value)
example : ¬ Checks .pure (.call .pure (.use .output)) := by
  intro h
  cases h with | call sub => cases sub

example (ev : Event) : ¬ Emits active [] forwarded ev := by
  intro h
  cases h with | call sub => cases sub with | forward mem _ => cases mem

example (ev : Event) : ¬ Emits active [permit] (.use .output) ev := by
  intro h
  cases h with
  | use mem same _ =>
    cases mem with
    | head => contradiction
    | tail _ rest => cases rest

example (ev : Event) : ¬ Emits expired [permit] forwarded ev := by
  intro h
  cases h with
  | call sub => cases sub with
    | forward _ attempt => cases attempt with | use _ _ live => contradiction
