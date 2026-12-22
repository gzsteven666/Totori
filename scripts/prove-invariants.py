"""Run with uv run --no-project --with z3-solver==4.13.4.0 scripts/prove-invariants.py.
These are models of the Swift rules, not a verified translation of Swift.
"""
from z3 import And, Bool, If, Implies, Ints, Not, Or, RealVal, Reals, Solver, sat, unsat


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

# Each retry consumes one of the two fallback choices. Success and timeout terminate.
pro, subs, failed, timeout = map(Bool, ("pro", "subs", "failed", "timeout"))
retry = And(failed, Not(timeout), Or(pro, subs))
budget = If(pro, 1, 0) + If(subs, 1, 0)
remaining = If(And(pro, subs), 1, 0)
check("retry: decreases", Implies(retry, And(remaining == budget - 1, remaining >= 0)))
