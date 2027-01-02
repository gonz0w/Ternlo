"""Finite warehouse schedules. A crash retains just the committed projection."""
from collections import deque
from dataclasses import dataclass, field, replace

# All requests start at depot 1. Destination indices are zero-based.
REQUESTS = ((1, 7), (2, 21), (1, 73))
STEPS = {"new": "D", "held": "C", "refunding": "F"}


@dataclass(frozen=True)
class State:
    available: tuple = (100, 100, 100)
    held: int = 0
    phase: tuple = ("new",) * 3
    credits: tuple = (0,) * 3
    pending: frozenset = frozenset()
    acked: frozenset = frozenset()


@dataclass
class Report:
    failure: tuple | None = None
    cuts: set = field(default_factory=set)
    finished: bool = False
    duplicate_ack: bool = False
    reordered: bool = False
    states: int = 0


def propose(s, i, step, dedup):
    dest, units = REQUESTS[i]
    stock, held = list(s.available), s.held
    phases, counts = list(s.phase), list(s.credits)
    if step != STEPS.get(phases[i]):
        # Negative control re-executes an unacknowledged successful credit.
        if dedup or step != "C" or phases[i] != "done" or (i, step) not in s.pending:
            return None
    if step == "D":
        if stock[0] >= units:
            stock[0] -= units
            held += units
            phases[i] = "held"
        else:
            phases[i] = "rejected"
    elif step == "C":
        if stock[dest] + units <= 120:
            stock[dest] += units
            held -= units
            counts[i] += 1
            phases[i] = "done"
        else:
            phases[i] = "refunding"
    else:
        stock[0] += units
        held -= units
        phases[i] = "compensated"
    return replace(s, available=tuple(stock), held=held, phase=tuple(phases),
                   credits=tuple(counts))


def acknowledge(s, event):
    return replace(s, pending=s.pending - {event}, acked=s.acked | {event})


def successors(s, report, dedup):
    for event in sorted(s.pending | s.acked):
        after = acknowledge(s, event)
        if event in s.acked:
            assert after == s
            report.duplicate_ack = True
        yield "ack" + str(event), after

    for i in range(len(REQUESTS)):
        for step in "DCF":
            event = (i, step)
            label = f"{i}{step}"
            proposal = propose(s, i, step, dedup)
            if proposal is None:
                # A retry can return a receipt for a committed step.
                if event in s.pending:
                    yield label + "?", acknowledge(s, event)
                elif s.phase[i] == "new" and step != "D":
                    report.reordered = True
                    yield label + " early", s
                continue
            report.cuts.add((i, step, "before"))
            yield label + " aborted", s
            report.cuts.add((i, step, "ack"))
            yield label, acknowledge(proposal, event)
            report.cuts.add((i, step, "after"))
            yield label + "!", replace(proposal, pending=s.pending | {event})


def explore(dedup=True):
    report = Report()
    todo = deque([(State(), ())])
    seen = {State()}
    while todo:
        s, trace = todo.popleft()
        report.states += 1
        reserved = sum(REQUESTS[i][1] for i, p in enumerate(s.phase)
                       if p in ("held", "refunding"))
        if (max(s.credits) > 1 or sum(s.available) + s.held != 300
                or s.held != reserved or min(s.available) < 0
                or max(s.available[0] + s.held, *s.available[1:]) > 120):
            report.failure = trace
            return report
        if s.phase == ("done", "compensated", "rejected") and not s.pending:
            report.finished = True
        for label, nxt in successors(s, report, dedup):
            if nxt not in seen:
                seen.add(nxt)
                todo.append((nxt, trace + (label,)))
    return report
