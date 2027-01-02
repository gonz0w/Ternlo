import Core
open Ternlo

def nextValue := Expr.add (.var 0) (.lit 1)
def quotient := Expr.div (.lit 100) nextValue
def result := Expr.bind nextValue
  (.positive (.var 0) (.div (.lit 100) (.var 0)) (.div (.lit 1) (.var 1)))

#guard run 0 (start [3] result) == none
#guard run 60 (start [3] result) == some (.value 25, [3, 1, 4, 100, 4])
#guard run 60 (start [-1] result) == some (.value (-1), [-1, 1, 0, 1, -1])
#guard run 60 (start [0] result) == some (.value 100, [0, 1, 1, 100, 1])
#guard run 60 (start [-1] quotient) == some (.zeroDivisor, [100, -1, 1])
#guard run 60 (start [] (.var 0)) == some (.unbound, [])
#guard run 60 (start [] (.div (.lit (-5)) (.lit 2))) == some (.value (-2), [-5, 2])

def render (e : Expr) (n : Int) : String :=
  match run 60 (start [n] e) with
  | some (.value v, _) => toString v
  | some (.zeroDivisor, _) => "badarith"
  | _ => "unexpected"

#eval IO.println (String.intercalate "," [render result 3, render result (-1),
  render result 0, render quotient (-1), render quotient (-4),
  render (.div (.var 0) (.lit 2)) (-5)])
