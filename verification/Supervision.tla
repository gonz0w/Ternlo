------------------------- MODULE Supervision -------------------------
EXTENDS Naturals, Sequences, FiniteSets
CONSTANT CheckAlias
Clients == {1, 2}
VARIABLES gen, phase, ref, sent, waiting, queue, replies, wrong
vars == <<gen, phase, ref, sent, waiting, queue, replies, wrong>>

Init ==
  /\ gen = 1 /\ phase = "up"
  /\ ref = [c \in Clients |-> 1]
  /\ sent = [c \in Clients |-> 0]
  /\ waiting = sent /\ queue = <<>> /\ replies = {} /\ wrong = FALSE

Resolve(c) ==
  /\ phase = "up" /\ ref[c] # gen /\ waiting[c] = 0
  /\ ref' = [ref EXCEPT ![c] = gen]
  /\ UNCHANGED <<gen, phase, sent, waiting, queue, replies, wrong>>

Ask(c) ==
  /\ phase = "up" /\ ref[c] = gen
  /\ Len(queue) < 2 /\ sent[c] < 2 /\ waiting[c] = 0
  /\ sent' = [sent EXCEPT ![c] = @ + 1]
  /\ waiting' = [waiting EXCEPT ![c] = sent'[c]]
  /\ queue' = Append(queue, [client |-> c, id |-> sent'[c], worker |-> ref[c]])
  /\ UNCHANGED <<gen, phase, ref, replies, wrong>>

Serve ==
  /\ phase = "up" /\ queue # <<>>
  /\ LET m == Head(queue) IN
       replies' = IF waiting[m.client] = m.id THEN replies \cup {m} ELSE replies
  /\ queue' = Tail(queue)
  /\ UNCHANGED <<gen, phase, ref, sent, waiting, wrong>>

Timeout(c) ==
  /\ waiting[c] # 0
  /\ waiting' = [waiting EXCEPT ![c] = 0]
  /\ UNCHANGED <<gen, phase, ref, sent, queue, replies, wrong>>

Deliver(m) ==
  /\ m \in replies
  /\ LET c == m.client
         current == waiting[c] = m.id
         accept == current \/ (~CheckAlias /\ m.worker # gen /\ ref[c] = gen /\ waiting[c] # 0)
     IN /\ waiting' = IF accept THEN [waiting EXCEPT ![c] = 0] ELSE waiting
        /\ wrong' = (wrong \/ (accept /\ ~current))
  /\ replies' = replies \ {m}
  /\ UNCHANGED <<gen, phase, ref, sent, queue>>

Crash ==
  /\ phase = "up" /\ phase' = IF gen = 1 THEN "down" ELSE "exhausted"
  /\ queue' = <<>>
  /\ UNCHANGED <<gen, ref, sent, waiting, replies, wrong>>

Restart ==
  /\ phase = "down" /\ gen' = gen + 1 /\ phase' = "up"
  /\ UNCHANGED <<ref, sent, waiting, queue, replies, wrong>>

Revoke ==
  /\ phase \in {"up", "down"} /\ phase' = "closed" /\ queue' = <<>>
  /\ UNCHANGED <<gen, ref, sent, waiting, replies, wrong>>

Next == Crash \/ Restart \/ Revoke \/ Serve
        \/ (\E c \in Clients : Resolve(c) \/ Ask(c) \/ Timeout(c))
        \/ (\E m \in replies : Deliver(m))

Mailbox == /\ Len(queue) <= 2 /\ gen \in 1..2
           /\ \A i \in 1..Len(queue) : phase = "up" /\ queue[i].worker = gen
ReplyIdentity == ~wrong
=====================================================================
