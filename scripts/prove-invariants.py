"""Run with uv run --no-project --with z3-solver==4.13.4.0 scripts/prove-invariants.py.
These are models of the Swift rules, not a verified translation of Swift.
"""
from z3 import (And, Bool, Consts, Datatype, FPVal, Float64, If, Implies, IntSort, Ints, Not, Or, RealVal, Reals, RNE,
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
hw = Bool("hardware_decoder")
retry = And(failed, Not(timeout), Or(pro, hw))
old_count = If(And(failed, Not(timeout), Not(pro), k > 0), 0, k)
check("legacy retry preserves subtitles", old_count == k, k == 1, counterexample=True)
# MKV hardware decode and ProRes hardware encoding are mutually exclusive.
next_hw = And(hw, Not(retry))
next_pro = And(pro, Not(And(retry, Not(hw))))
check("retry: no remaining hardware choice", Implies(retry, Not(Or(next_hw, next_pro))), Not(And(pro, hw)))
check("retry: combined hardware would need another fallback", Implies(retry, Not(Or(next_hw, next_pro))),
      counterexample=True)
check("retry: timeout is final", Not(retry), timeout)

# Project copyPlan onto any one present audio track. "other_ok" covers all remaining tracks.
preset, inspected, movie, webm, mkv, compatible, same, audio_ok, pcm, other_ok = map(
    Bool, ("preset", "inspected", "eligible_movie", "webm", "mkv", "compatible_video", "same",
           "compatible_track", "mkv_pcm", "other_tracks_compatible"))
eligible = And(inspected, Not(preset))
remux = And(eligible, movie, Not(same), compatible, audio_ok, other_ok)
audio_copy = And(eligible, Or(movie, And(mkv, webm)), Or(audio_ok, And(mkv, pcm)))
check("movie: incompatible audio prevents remux", Not(remux), Not(And(audio_ok, other_ok)))
check("movie: remux preserves present audio", audio_copy, remux)
check("movie: explicit quality disables copying", Not(Or(remux, audio_copy)), preset)
check("movie: audio copy implies video copy", Implies(audio_copy, remux), same, counterexample=True)
check("movie: mixed tracks must all be re-encoded", Not(audio_copy), movie, audio_ok, Not(other_ok),
      counterexample=True)
check("movie: eligible track survives incompatible neighbors", audio_copy,
      eligible, movie, audio_ok, Not(other_ok))
check("movie: never copy unsupported audio", Not(audio_copy), Not(audio_ok), Not(And(mkv, pcm)))

# Petal radius before rounding. At least one axis separates the two inflated rectangles.
dx, dy, width_x, height_y, radius = Reals("dx dy width_x height_y radius")
bounds = [dx > 0, dy > 0, width_x > 0, height_y > 0, radius >= low(width_x/dx, height_y/dy)]
check("petals: axis separation", Or(dx * radius >= width_x, dy * radius >= height_y), *bounds)
# If a projection is near zero Swift uses infinity for that axis.
check("petals: vertical projection only", dy * radius >= height_y,
      dy > 0, height_y > 0, radius >= height_y / dy)

# Contiguous image groups. Each iteration writes offset exactly once (dispatch contract).
base, width, total, x, y = Ints("base width total x y")
group = [0 <= base, base < total, 1 <= width, width <= 8, width <= total - base]
stop = base + width
check("batch: strictly less work", And(0 <= total - stop, total - stop < total - base), *group)
check("batch: distinct ordered slots", And(base <= base + x, base + x < base + y, base + y < total),
      *group, 0 <= x, x < y, y < width)
check("batch: prefix, group and cancelled suffix partition",
      If(x < base, 1, 0) + If(And(x >= base, x < stop), 1, 0) + If(x >= stop, 1, 0) == 1,
      *group, 0 <= x, x < total)

# Exact arithmetic for the application progress formula. A prior success was removed before retry.
old_count, kept = Ints("original_count remaining_successes")
f, g = Reals("fraction next_fraction")
check("retry: old completed count is nonnegative", kept - (old_count - total) >= 0,
      old_count == 2, kept == 0, total == 1, counterexample=True)
current, later = base + f * width, base + g * width
check("retry: bounded and monotone within each group", And(0 <= current, current <= later, later <= stop),
      *group, f >= 0, f <= g, g <= 1)
check("retry: positive progress before first completion", And(current > 0, current < total),
      *group, base == 0, f > 0, f < 1)

# A normalized stem consists of a base plus zero or more canonical numeric suffixes.
# A numbered stem has a unique parent. Swift can also conservatively serialize extra names.
Stem = Datatype("Stem")
Stem.declare("raw", ("base", IntSort()))
Stem.declare("numbered", ("parent", Stem), ("suffix", IntSort()))
Stem = Stem.create()
left, right = Consts("left right", Stem)
i, j = Ints("left_candidate right_candidate")
a = If(i == 1, left, Stem.numbered(left, i))
b = If(j == 1, right, Stem.numbered(right, j))
distinct = [left != right, i >= 1, j >= 1]
check("naming: different input stems suffice", a != b, *distinct,
      right == Stem.numbered(left, 2), i == 2, j == 1, counterexample=True)
check("naming: independent candidate sets", a != b, *distinct,
      Implies(Stem.is_numbered(left), Stem.parent(left) != right),
      Implies(Stem.is_numbered(right), Stem.parent(right) != left))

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

# Change counts are monotone and each replacement advances the count (no wrap).
# A replacement while reading or between two reads need not preserve a selection.
idle, begin, during, finish, displayed = Ints("idle begin during finish displayed")
order = [idle < begin, begin <= during, during <= finish]
check("drag: two reads always agree", displayed == during, *order, displayed >= finish,
      counterexample=True)
check("drag: stable read is the validated generation", And(during == begin, displayed > idle),
      *order, begin == finish, displayed == during)

# Division guard w <= min(remaining, 12 MP) / h. q,r encode Euclidean division.
remaining, w, h, q, r = Ints("remaining w h q r")
limit = low(remaining, 12_000_000)
check("images: multiplication and subtraction stay in bounds",
      And(w*h <= 12_000_000, remaining - w*h >= 0, remaining - w*h < remaining),
      remaining <= 48_000_000, w > 0, h > 0, w <= q, q*h + r == limit, 0 <= r, r < h)

# Hold path, size and mtime fixed. Model an atomic replacement with a different inode.
old_inode, new_inode = Ints("old_inode new_inode")
check("old thumbnail: equal size and date imply same inode", old_inode == new_inode,
      old_inode != new_inode, counterexample=True)
check("thumbnail: changed inode invalidates key", Not(And(before == after, old_inode == new_inode)),
      old_inode != new_inode)

# Cleanup deletes all outputs in the selected directory. Assume unique, disjoint batch roots.
owner, other, entry = Ints("owner other entry")
check("global cleanup protects another batch", entry != owner,
      entry == other, owner == other, counterexample=True)
check("private cleanup protects another batch", entry != owner, entry == other, owner != other)

# ConversionCancellation.registerProcess/unregisterProcess/cancel linearize under the token lock.
# For one registration, compare dispatch under lock with the contract defined by event order.
# A cancel owns detached callbacks even if unregisterProcess returns before the callback starts.
reg, remove, first, second, delivery = Ints("reg remove first second delivery")
events = [reg < remove, first < second, reg != first, remove != first, reg != second, remove != second]
late = first < reg
detached = And(reg < first, first < remove)
deliveries = If(late, 1, 0) + If(detached, 1, 0)
check("cancel: exactly once unless removed first", deliveries == If(first < remove, 1, 0), *events)
check("cancel: missing late callback", If(detached, 1, 0) == If(first < remove, 1, 0),
      *events, late, counterexample=True)
check("cancel: unregister always forbids later execution", delivery < remove,
      *events, detached, delivery > first, delivery != remove, counterexample=True)
check("cancel: second cancellation sees empty registry",
      Not(And(reg < second, second < remove, Not(late), Not(detached))), *events)

# TrimExport's setts filter, in subtitle time-base units before rounding.
# FFmpeg's -t excludes starts >= the selected duration. noise drops expired packets.
pts, duration, limit, at = Reals("subtitle_pts packet_duration clip_duration sample_time")
emitted = And(pts < limit, pts + duration > 0)
start = high(0, pts)
length = high(0, low(pts + duration, limit) - start)
valid = [duration > 0, limit > 0]
check("trim: no packet outside clip", Implies(emitted, And(
    start >= 0, length > 0, start + length <= limit, length <= duration)), *valid)
check("trim: identical visible time set",
      And(emitted, start <= at, at < start + length) == And(0 <= at, at < limit, pts <= at, at < pts + duration),
      *valid)
check("trim: clipping start alone is enough", start + duration <= limit, *valid,
      pts < 0, pts + duration < limit, emitted, counterexample=True)
check("trim: unknown packet duration gives visible output", length > 0,
      pts > 0, limit > pts, duration == 0, counterexample=True)

# Shell.ProcessControl. Under its lock, an old wakeup rechecks the current idle
# deadline. This assumes monotonic time, finite positive intervals and a running process.
began, touched, now, idle, hard = Ints("began touched now idle hard")
clock = [0 <= began, began <= touched, touched <= now, idle > 0, hard > 0]
previous = low(began + hard, began + idle)
current = low(began + hard, touched + idle)
check("timer: no early stop after progress", now < current,
      *clock, now >= previous, now < began + hard, now - touched < idle)
check("timer: stale deadline is still valid", now >= current,
      *clock, now >= previous, counterexample=True)
check("timer: hard timeout cannot be postponed", now >= current, *clock, now >= began + hard)
check("timer: next deadline does not move backwards", current >= previous, *clock)

# ConversionResult. Each row contributes exactly one count, and no retained
# original enters a retry. Historically separate optional fields allowed contradictions.
result = Datatype("Outcome")
for case in ("converted", "retained", "failed", "cancelled"):
    result.declare(case)
result = result.create()
(item,) = Consts("item", result)
states = [item == tag for tag in (result.converted, result.retained, result.failed, result.cancelled)]
retry = Or(item == result.failed, And(Bool("include_cancelled"), item == result.cancelled))
check("outcome: partition", sum(If(flag, 1, 0) for flag in states) == 1)
check("outcome: completed work excluded from retry", Not(retry),
      Or(item == result.converted, item == result.retained))
