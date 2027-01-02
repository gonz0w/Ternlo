import Lowering

open Lowering
example (p : Primitive) (e : Expr) (ρ : Env) (x y : Int) :
    run p ρ x y (lower e) = source p ρ e := simulation p e ρ x y

example (p : Primitive) (i : IR) (s : Frame) :
    eval p s (emit i) = encode (run p s.locals s.first s.second i) := emission p i s

example (p : Primitive) (e : Expr) (s : Frame) :
    finish (eval p s (emit (lower e))) =
      (checkedReply (source p s.locals e).1, (source p s.locals e).2) := boundary p e s
