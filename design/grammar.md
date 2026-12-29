# Phase 0.7 · Ternlo surface grammar

This is a reviewable EBNF draft for the existing examples and byte patterns. The [front end](../compiler/README.md) implements a tested subset. Full ambiguity testing remains open. Quoted text is literal, brackets mean optional, braces repeat, parentheses group and | separates alternatives. A final period ends each production. In a delimited comma list allow a trailing comma after a nonempty list. This convenience never turns a grouped expression into a one-element tuple.

## Lexical contract

- Source is UTF-8. NAME starts with a lowercase ASCII letter or underscore followed by a letter, then ASCII letters, digits or underscores. TYPE starts uppercase. Uppercase constant names share the TYPE token. A lone underscore is a wildcard. Self is a special TYPE in implementations and interface signatures. Check snake_case, PascalCase and constant styling separately.
- Hard keywords include module, import, as, pub, opaque, type, interface, impl, for, fn, pure, actor, let, if, else, match, in, using, break, continue, const, where, true and false. Other literal words such as supervisor, ask, map, bytes and set are contextual. The same spelling can name a local binding or member outside its special context.
- INT is decimal digits with optional single underscores between digits. NUMBER includes INT, fractions with digits on both sides of the decimal point, decimal literals ending in d and integer durations suffixed ms, s, m or h. A leading minus is an operator. Prefer ..= over .. over . and => over =. Numeric scanning must stop before a range.
- STRING includes quoted, raw and multiline literals as specified in [Values](values.md). Ordinary interpolation recursively parses a balanced expression, including nested strings. Escape literal braces by doubling them. Raw strings consume characters until the next double quote. Treat // as a line comment outside strings and retain /// for documentation.
- NL is a logical line break. Discard blank lines, leading and trailing breaks inside delimiters and breaks after tokens requiring an operand or before continuation dots and pipelines. Inside parentheses and square brackets suppress breaks except in nested brace blocks. A break after an opening brace or before a closing brace is padding. Commas delimit list items across lines. Keep else attached to the preceding if. Require the opening block brace on the header line in this draft. Source ends after the final declaration with an optional final newline.
- In type contexts parse two consecutive closing angle brackets as separate closers. In pattern contexts use << and >> to delimit a binary pattern. There are no shift operators or explicit generic arguments on value calls.

## Files, declarations and types

```ebnf
file = "module" path { NL import } { NL declaration } [ NL ] .
path = NAME { "." NAME } .
import = "import" path [ "as" NAME | "." "{" symbol { "," symbol } "}" ] .
symbol = NAME | TYPE .
declaration = { attribute NL } ( implementation | [ "pub" ] public_item ) .
attribute = "@" NAME [ "(" [ arguments ] ")" ] .
public_item = function | data | interface | actor | persistent_actor | supervisor | constant .
constant = "const" TYPE ":" ty "=" expr .
function = signature block .
signature = [ "pure" ] "fn" NAME [ generics ] parameters [ "->" output ] .
parameters = "(" [ parameter { "," parameter } ] ")" .
parameter = NAME [ ":" ty ] [ "=" expr ] .
output = ty [ "!" ty ] .
ty = named_type | [ "pure" ] "fn" "(" [ types ] ")" "->" output
   | "(" ty "," ty { "," ty } ")" .
named_type = { NAME "." } TYPE [ "<" types ">" ] .
types = ty { "," ty } .
generics = "<" bound { "," bound } ">" .
bound = TYPE [ ":" named_type { "+" named_type } ] .
data = [ "opaque" ] "type" TYPE [ generics ] ( record | variants | refinement ) .
record = "{" field { "," field } "}" .
field = NAME ":" ty .
variants = "{" variant { "," variant } "}" .
variant = TYPE [ "(" types ")" ] .
refinement = "=" named_type "where" ( "value" | "length" ) "in" interval .
interval = signed_int "..=" signed_int .
signed_int = [ "-" ] INT .
interface = "interface" TYPE [ generics ] "{" signature { NL signature } "}" .
implementation = "impl" [ generics ] named_type "for" named_type
                 "{" function { NL function } "}" .
persistent_actor = "persistent" "actor" TYPE "{" "state" NAME ":" ty "=" expr
                   NL "snapshot" "every" INT NL "apply" "(" NAME ":" ty ")" block "}" .
actor = "actor" TYPE [ generics ] "{" "state" NAME ":" ty "=" expr
        NL handler { NL handler } "}" .
handler = ( "on" TYPE parameters | "ask" TYPE parameters "->" ty ) block .
supervisor = "supervisor" TYPE "{" setting { NL setting } NL child { NL child } "}" .
setting = NAME ":" expr .
child = "child" NAME ":" named_type "=" expr .
```

Type checking enforces signatures for public and recursive functions, the stricter parameter rules of actor and interface declarations, trailing defaults, visibility, purity and release safety. A function type extends rightward through its return type. In the approved disambiguation, consume ! at the innermost return arrow first. Keep an outer fallible function returning a callback explicit with Result when necessary. Treat supervisor setting names as a closed list. Import parsing stops before .{. No top-level executable expressions.

## Blocks and expressions

```ebnf
block = "{" [ statement { NL statement } ] "}" .
statement = "let" pattern [ ":" ty ] "=" expr | "break" | "continue" | expr .
expr = lambda | pipeline .
lambda = ( NAME | "_" | "(" [ NAME { "," NAME } ] ")" ) "=>" expr .
pipeline = disjunction { "|>" stage } .
stage = symbol { "." symbol } call .
disjunction = conjunction { "||" conjunction } .
conjunction = comparison { "&&" comparison } .
comparison = sum [ ( "==" | "!=" | "<" | ">" | "<=" | ">=" ) sum ] .
sum = product { ( "+" | "-" ) product } .
product = unary { ( "*" | "/" | "%" ) unary } .
unary = ( "!" | "-" ) unary | postfix .
postfix = primary { "." symbol | call | "?" } .
call = "(" [ arguments ] ")" .
arguments = argument { "," argument } .
argument = ".." expr | NAME ":" expr | "." NAME | expr .
primary = literal | symbol | group | collection | conditional | choice | loop | lease | block .
literal = NUMBER | STRING | "true" | "false" .
group = "(" [ expr [ "," expr { "," expr } ] ] ")" .
collection = "[" [ comprehension | elements ] "]"
           | "bytes" "[" [ elements ] "]"
           | "map" "{" [ entry { "," entry } ] "}"
           | "set" "{" [ elements ] "}" .
elements = element { "," element } .
element = [ ".." ] expr .
entry = expr ":" expr .
comprehension = "for" pattern "in" pipeline [ "if" guard ] "=>" expr .
conditional = "if" expr block [ "else" ( conditional | block ) ] .
choice = "match" expr "{" arm { "," arm } "}" .
arm = pattern [ "if" guard ] "=>" expr .
guard = pipeline .
loop = "for" pattern "in" expr block .
lease = "using" NAME "=" expr block .
```

Recognize lambda heads only with an immediately following =>. For comprehension source and filter use the same delimiter rule as match guards, parsing up to the arm arrow and requiring parentheses around a lambda there. Use the comprehension alternative after [ for. A pipeline stage must end in a call. Therefore write (raw |> parse())? for propagation. Limit .. arguments to record updates and list tails, and .field to a known unary callback position. Enforce Unit for loop bodies and nonfinal expressions. An NL separates statements. A break keyword exits a loop.

A contextual collection name before a brace can conflict with a header such as match map { ... }. Prefer the header block in header position. Parenthesize a map or set literal in that position, as in match (map { "a": 1 }) { ... }. A for expression as a collection element also requires parentheses. Check these provisional rules with parser fixtures before freezing the syntax.

## Patterns

```ebnf
pattern = "_" | NAME | signed_int [ "..=" signed_int ] | STRING | "true" | "false"
        | "(" [ pattern "," pattern { "," pattern } ] ")" | list_pattern
        | constructor | binary .
constructor = { NAME "." } TYPE [ "." TYPE ] [ "(" [ payload ] ")" ] .
payload = pattern { "," pattern } | field_pattern { "," field_pattern } [ "," ".." ] | ".." .
field_pattern = NAME ":" pattern .
list_pattern = "[" [ rest | pattern { "," pattern } [ "," rest ] ] "]" .
rest = ".." ( NAME | "_" ) .
binary = "<<" [ rest | segment { "," segment } [ "," rest ] ] ">>" .
segment = ( NAME | "_" | signed_int ) ":" FORMAT
        | ( NAME | "_" ) ":" "bytes" "(" ( INT | NAME ) ")" .
```

FORMAT is u8 or i8, or u/i followed by 16, 32 or 64 and be/le. Check literal bounds against the format. Interpolated strings are expressions, never patterns. Resolve constructors by qualification or expected type. Check exhaustiveness after validating each pattern. Only irrefutable patterns may bind with let or for.

## Before freezing

Build positive and negative syntax fixtures from each chapter. Resolve contextual names, newlines, nested generic closers, function type error binding and the distinction between comprehensions and ordinary lists. A grammar alone cannot enforce capabilities, exhaustiveness or resource lifetimes.
