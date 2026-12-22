"""Run with uv run --no-project --with z3-solver==4.13.4.0 scripts/prove-invariants.py.
These are models of the Swift rules, not a verified translation of Swift.
"""
from z3 import (And, Bool, FPVal, Float64, If, Implies, Ints, Not, Or, RealVal, Reals, RNE,
                Solver, fpAdd, fpDiv, fpEQ, fpMul, sat, unsat)


def check(name, claim, *assumptions, counterexample=False):
    solver = Solver()
    solver.add(*assumptions)
    if solver.check() != sat:
        raise RuntimeError(f"{name}: inconsistent assumptions")
    solver.add(Not(claim))
    status = solver.check()
    if status != (sat if counterexample else unsat):
        raise RuntimeError(f"{name}: {status}")
    print(name, status, solver.model() if counterexample else "")


def low(a, b):
    return If(a < b, a, b)


def high(a, b):
    return If(a > b, a, b)


# Membership of one arbitrary output in a prefix. Base = full catalog.
prefix, allowed, other = map(Bool, ("prefix", "allowed", "other"))
check("intersection: duplicate", And(prefix, allowed, allowed) == And(prefix, allowed))
check("intersection: permutation", And(prefix, allowed, other) == And(prefix, other, allowed))
check("intersection: shrinking", Implies(And(prefix, allowed), prefix))

# EditorGeometry.normalized, one axis. Inputs are coordinates after division by the fitted size.
x, y, minimum = Reals("x y minimum")
a, b = [low(1, high(0, v)) for v in (x, y)]
width = high(minimum, high(a, b) - low(a, b))
start = low(low(a, b), 1 - width)
check("drag: contained", And(start >= 0, width >= minimum, start + width <= 1,
                             start <= low(a, b), start + width >= high(a, b)),
      minimum >= 0, minimum <= 1)
old_start = high(0, low(x, y))
old_width = high(RealVal("0.02"), low(1, high(x, y)) - old_start)
check("old crop", old_start + old_width <= 1, x == RealVal("0.99"), y == 1, counterexample=True)

# Bitrate at the clamping step, before conversion to integer kb/s.
estimate, source = Reals("estimate source")
rate = low(50000000, high(500000, low(estimate, source)))
check("bitrate: bounds", And(rate >= 500000, rate <= 50000000,
                             Implies(source >= 500000, rate <= source)), source > 0, estimate >= 0)
check("unconditional source cap", rate <= source, source == 100000, estimate == 800000, counterexample=True)

# Subtitle loop. i inputs consumed, k tracks retained, index of next output = k.
i, k = Ints("i k")
keep = Bool("keep")
after = If(keep, k + 1, k)
check("subtitle: induction", And(after >= 0, after <= i + 1, Or(after == k, after == k + 1)),
      i >= 0, k >= 0, k <= i)

# Four arguments per retained subtitle. The full-map guard rejects any skipped track.
check("subtitle: full mapping forces every step", And(keep, k == i),
      i >= 0, k >= 0, k <= i, 4 * after == 4 * (i + 1))

pro, failed, timeout = map(Bool, ("pro", "failed", "timeout"))
retry = And(failed, Not(timeout), pro)
old_count = If(And(failed, Not(timeout), Not(pro), k > 0), 0, k)
check("legacy retry preserves subtitles", old_count == k, k == 1, counterexample=True)
# Hardware is the only retryable encoder. On retry it is replaced by software.
next_pro = And(pro, Not(retry))
check("retry: no second retry", Not(And(retry, next_pro)))

# Contiguous image groups. Each iteration writes offset exactly once (dispatch contract).
base, width, total, x, y = Ints("base width total x y")
group = [0 <= base, base < total, 1 <= width, width <= 4, width <= total - base]
stop = base + width
check("batch: strictly less work", And(0 <= total - stop, total - stop < total - base), *group)
check("batch: distinct ordered slots", And(base <= base + x, base + x < base + y, base + y < total),
      *group, 0 <= x, x < y, y < width)
check("batch: prefix, group and cancelled suffix partition",
      If(x < base, 1, 0) + If(And(x >= base, x < stop), 1, 0) + If(x >= stop, 1, 0) == 1,
      *group, 0 <= x, x < total)

# PDF batches. Each non-empty flush publishes progress for contiguous pages in source order.
pages, end, batch, offset = Ints("pages end batch offset")
completed = end - batch + offset + 1
window = [1 <= batch, batch <= 3, batch <= end, end <= pages, 0 <= offset, offset < batch]
check("PDF: batch bounds", And(1 <= completed, completed <= end,
                              Implies(offset == batch - 1, completed == end)), *window)
check("PDF: first page after flush", completed == end - batch + 1, *window, offset == 0)
check("PDF: increasing progress", 5 * pages + 95 * completed > 5 * pages + 95 * (completed - 1), *window)

# The actual Double evaluation order matters. Test IEEE binary64 with round-to-nearest-even.


def double(n):
    return FPVal(n, Float64())


def progress(n, old):
    a, b, count = double(0.05), double(0.95), double(n)
    mode = RNE()
    step = (fpDiv(mode, fpMul(mode, b, count), count) if old else
            fpMul(mode, b, fpDiv(mode, count, count)))
    return fpAdd(mode, a, step)


check("old PDF progress at 3 pages", fpEQ(progress(3, True), double(1)), counterexample=True)
check("PDF completion at 1..128 pages", And(*[fpEQ(progress(n, False), double(1)) for n in range(1, 129)]))

# Old cache stored a stamp only after conversion. A replacement during conversion could
# get a hit despite the result coming from a different source. Stamps are observations,
# not a claim that matching metadata guarantees identical file content.
before, after, lookup = Ints("before after lookup")
check("old snapshot: replacement", Implies(after == lookup, before == lookup),
      before == 1, after == 2, counterexample=True)
check("pre-conversion snapshot: replacement", Not(before == lookup), before != after, lookup == after)
