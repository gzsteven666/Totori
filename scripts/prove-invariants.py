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

# EXIF orientation as a permutation of the input pixel lattice. These are
# top-left pixel indices. A fixed orientation can reverse either axis, then swap.
w, h, x, y, u, v, tag = Ints("image_width image_height px py qx qy exif")
valid = [w > 0, h > 0, tag >= 1, tag <= 8, x >= 0, x < w, y >= 0, y < h]


def oriented(col, row):
    a = If(Or(tag == 2, tag == 3, tag == 7, tag == 8), w - 1 - col, col)
    b = If(Or(tag == 3, tag == 4, tag == 6, tag == 7), h - 1 - row, row)
    return If(tag >= 5, b, a), If(tag >= 5, a, b)


a, b = oriented(x, y)
c, d = oriented(u, v)
check("orientation: contained after axis change", And(0 <= a, a < If(tag >= 5, h, w),
                                                       0 <= b, b < If(tag >= 5, w, h)), *valid)
check("orientation: distinct pixels never share a destination", Or(a != c, b != d), *valid,
      u >= 0, u < w, v >= 0, v < h, Or(x != u, y != v))
check("orientation: checking dimensions detects all mirrors", And(a == x, b == y), *valid,
      tag == 2, w == 2, h == 1, counterexample=True)

# A directory entry can be a dangling symlink. Model an exclusive rename
# linearized by the volume, with no third-party removal between the two attempts.
regular, link, target = map(Bool, ("ordinary_entry", "link", "target_exists"))
occupied = Or(regular, link)
follows = Or(regular, And(link, target))
check("naming: following links suffices", Implies(Not(follows), Not(occupied)),
      Not(regular), link, counterexample=True)
first_success = Not(occupied)
second_success = Not(Or(occupied, first_success))
check("naming: one exclusive winner for a vacant name",
      If(first_success, 1, 0) + If(second_success, 1, 0) == If(occupied, 0, 1))

# Event flags and persisted masks have different encodings. The four supported
# keys are independent, a mode is selected by the first match in priority order.
actions, tools, convert = map(Bool, ("actions_key", "tools_key", "convert_key"))
winner = If(actions, 3, If(tools, 2, If(convert, 1, 0)))
check("key map: only unclaimed conversion key is effective",
      (winner == 1) == And(convert, Not(actions), Not(tools)))
check("key map: bound implies effective", winner == 1, convert, counterexample=True)

# The inverse has to place every destination pixel, even for non-square sources.
# Undo the optional swap, then undo each reflection about its own axis.
col, row = If(tag >= 5, b, a), If(tag >= 5, a, b)
check("orientation: inverse recovers original lattice coordinates",
      And(If(Or(tag == 2, tag == 3, tag == 7, tag == 8), w - 1 - col, col) == x,
          If(Or(tag == 3, tag == 4, tag == 6, tag == 7), h - 1 - row, row) == y), *valid)

# Millisecond timestamps of a 24 fps recording, losing 1 ms every 96 frames.
# Model the integer grid conversion, not the encoder's individual drop decisions.
(i,) = Ints("packet_number")
regular_pts = lambda n: (n * 1000 + 12) / 24
drift_pts = lambda n: regular_pts(n) - n / 96
frame_no = lambda t: (t * 24 + 500) / 1000
check("timing: regular cadence round-trip", frame_no(regular_pts(i)) == i, i >= 0)
delta = drift_pts(i + 1) - drift_pts(i)
check("timing: drifting source packets remain distinct", And(delta >= 40, delta <= 42), i >= 0)
check("timing: 24 Hz output ticks distinguish all drifting packets",
      frame_no(drift_pts(i)) < frame_no(drift_pts(i + 1)), i >= 0, i < 14399, counterexample=True)

# Batch scheduling. The processor budget leaves two cores free when possible,
# but a single sequential job must still be possible on smaller machines.
cpu, jobs, maximum = Ints("active_cpus remaining_jobs family_limit")
width = low(jobs, low(maximum, high(1, cpu - 2)))
valid_group = [cpu >= 1, jobs >= 1, maximum >= 1]
check("batch: nonempty work makes bounded progress",
      And(1 <= width, width <= jobs, width <= maximum, width <= cpu), *valid_group)
check("batch: leave two cores free when possible", cpu - width >= 2, *valid_group, cpu >= 3)
check("batch: positive width always leaves two cores free", cpu - width >= 2, *valid_group, counterexample=True)

# Source stems are compared in their normalized representation. A canonical suffix
# is the final " " + a decimal integer >= 2. The constructor is injective since
# splitting at that last space recovers parent and index. The Swift parser can
# also conservatively serialize non-canonical numbers such as "002".
Stem = Datatype("OutputStem")
Stem.declare("bare", ("identity", IntSort()))
Stem.declare("numbered", ("parent", Stem), ("suffix", IntSort()))
Stem = Stem.create()
left, right = Consts("left_stem right_stem", Stem)
i, j = Ints("left_index right_index")
left_path = If(i == 1, left, Stem.numbered(left, i))
right_path = If(j == 1, right, Stem.numbered(right, j))
legal = [i >= 1, j >= 1, left != right]
neighbors = Or(And(Stem.is_numbered(left), Stem.parent(left) == right),
               And(Stem.is_numbered(right), Stem.parent(right) == left))
check("filenames: distinct inputs can never collide", left_path != right_path,
      *legal, i == 2, j == 1, counterexample=True)
check("filenames: a group excludes intersecting output names", left_path != right_path,
      *legal, Not(neighbors))

# A directory hint certifies a prefix only under an observed generation with
# no intervening deletion. Test an arbitrary candidate k below the new cursor.
k, hint, chosen, old_gen, now_gen = Ints("slot hint chosen old_generation current_generation")
known, occupied, trusted = (Bool(name) for name in ("known", "occupied_now", "trusted"))
reuse = And(trusted, old_gen == now_gen)
start = If(reuse, hint, 2)
prefix = [k >= 2, hint >= 2, chosen >= start, Implies(k < hint, known),
          Implies(And(reuse, known), occupied), Implies(And(k >= start, k < chosen), occupied)]
check("filenames: extending a valid prefix leaves no earlier gap", Implies(k < chosen, occupied), *prefix)
check("filenames: an unchanged timestamp always implies a valid prefix", Implies(k < chosen, occupied),
      k == 2, hint == chosen, hint == 4, trusted, old_gen == now_gen, known, Not(occupied), counterexample=True)
check("filenames: after invalidation scan from first suffix", start == 2, Or(Not(trusted), old_gen != now_gen))

# Main window action, with a settled batch (at most one result per input).
total, failures, cancelled, ok = Ints("files failures cancelled converted")
running, selected = Bool("running"), Bool("selected_format")
recorded = failures + cancelled + ok
initial = Or(total == 0, recorded == 0)
coherent = [failures >= 0, cancelled >= 0, ok >= 0, total >= recorded]
start, again, working, retry, resume, reveal = range(6)
prior = If(running, working, If(initial, start, If(cancelled > 0, resume,
           If(failures > 0, retry, If(total - recorded > 0, again, reveal)))))
current = If(running, working, If(And(Not(initial), cancelled > 0), resume,
             If(And(Not(initial), failures > 0), retry, If(And(Not(initial), total <= recorded), reveal,
             If(initial, start, again)))))
available = And(Not(running), Or(And(total > 0, selected), And(Not(initial),
                Or(cancelled > 0, failures > 0, total <= recorded))))
check("tasks: a single control preserves the action", current == prior, *coherent)
check("tasks: target is required only for new work", available == If(prior == working, False,
      If(Or(prior == start, prior == again), And(total > 0, selected), True)), *coherent)
check("tasks: a second resume menu entry is unreachable",
      Not(And(Not(running), total > 0, recorded > 0, cancelled > 0, current != resume)), *coherent)
check("tasks: clearing the next target disables retry", Not(available),
      *coherent, Not(running), Not(selected), failures > 0, counterexample=True)

# Overlapping main-thread callbacks. An animation that finishes after the next
# launch may close the panel only when the most recent transition is also hide.
fade, begin, end, callback = Ints("fade new_begin new_end completion")
overlap = [fade < begin, begin < callback, begin < end]
want_visible = begin < end
pending = And(want_visible, callback < end)
check("progress panel: old completion cannot hide the next task", Not(pending), *overlap, counterexample=True)
order_out = Not(pending)
check("progress panel: guard preserves any live task", Not(And(order_out, begin < callback, callback < end)), *overlap)

# A reusable LibreOffice profile is under a nonblocking lock. Busy callers
# use their own fresh path. Try a clean profile after a failed reuse only.
exists, busy, primary_ok, fallback_ok = [Bool(s) for s in ("existed", "busy", "shared_ok", "fresh_ok")]
rerun = And(Not(busy), exists, Not(primary_ok))
attempts = 1 + If(rerun, 1, 0)
used_fallback = Or(busy, rerun)
success = Or(And(Not(busy), primary_ok), And(used_fallback, fallback_ok))
discard = And(rerun, fallback_ok)
check("office: at most two attempts, one when occupied", And(attempts <= 2, Implies(busy, attempts == 1)))
check("office: successful fallback under contention replaces the shared profile",
      discard, busy, exists, fallback_ok, counterexample=True)
check("office: only an existing failed profile with a working replacement is removed",
      Implies(discard, And(exists, Not(busy), Not(primary_ok), success)))

# With inclusive 0.5 ms tolerance both adjacent integer timestamps are eligible
# for a tie. FFmpeg rounds half a tick away from zero. Model nonnegative PTS,
# the exact 24000/1001 lattice and integer millisecond output.
t, frame = Ints("source_ms video_frame")
residual = frame * 1001 - 24 * t
projected = (frame * 1001 + 12) / 24
check("timing: half-ms distance alone suffices", t == projected, t == 500, frame == 12,
      residual >= -12, residual <= 12, counterexample=True)
check("timing: asymmetric millisecond interval is exact",
      (t == projected) == And(residual >= -12, residual < 12), t >= 0, frame >= 0)

# Rotation is same-directory, and the source is a regular file. The filesystem
# contract here is atomic replace or no change on failure.
archive_dir, can_move, regular = Bool("archive_is_dir"), Bool("can_move"), Bool("regular_log")
size, limit = Ints("log_size rotation_limit")
rotate = And(regular, size >= limit)
replace = And(rotate, can_move, Not(archive_dir))
check("log: delete-before-move always preserves a same-named directory",
      Not(And(rotate, archive_dir)), regular, archive_dir, size == limit, limit > 0, counterexample=True)
check("log: a directory cannot be replaced by a regular log", Implies(archive_dir, Not(replace)))
check("log: a sub-limit log is untouched", Not(replace), size >= 0, size < limit)

# HandprintCache maps each axis of the contact mark into a one-pixel inset.
# Here u is the coordinate normalized by the 480 x 976 design box.
span, u = Reals("ink_pixels ink_unit")
at = 1 + (span - 2)*u
reflected = 1 + (span - 2)*(1 - u)
check("ink: the mark and its mirror keep the inset on both axes",
      And(at >= 1, at <= span - 1, reflected >= 1, reflected <= span - 1, at + reflected == span),
      span >= 80, span <= 1024, u >= 0, u <= 1)

# Each axis limits travel along the rotated drip. The other axis may shorten it
# further. Reserve the stroke radius as well as one pixel for antialiasing.
root, radius, direction, drop, travel = Reals("ink_root ink_radius ink_direction ink_drop ink_travel")
margin = radius + 1
axis = [span >= 80, span <= 1024, radius > 0, root >= margin, root <= span - margin,
        direction >= -1, direction <= 1, drop > 0]
room = If(direction < 0, root, span - root) - margin
speed = If(direction < 0, -direction, direction)
cap = If(speed == 0, drop, low(drop, room / speed))
check("ink: keeping only the centerline in bounds protects the entire drip",
      root + direction*drop + radius <= span - 1, *axis, root + direction*drop == span - 1,
      counterexample=True)
position = root + direction*travel
check("ink: clipped drips keep room for their round ends",
      And(position >= margin, position <= span - margin), *axis, travel >= 0, travel <= cap)
width, height = Ints("ink_width ink_height")
check("ink: a single RGBA buffer fits the cache cost limit", 4*width*height <= 8*1024*1024,
      width >= 80, width <= 640, height >= 120, height <= 1024)

# Two trails have nine steps each, one every 300 ms. Normal motion gets a
# finite 30 Hz timeline. The last timestamp leaves 80 ms after the final fade.
idx, tick, newest = Ints("hand_index tick newest")
check("ink: the last tick covers every entrance",
      300*idx + 220 <= tick*1000/30, tick == 162, idx >= 0, idx <= 17)
first = If(newest < 12, 0, newest - 12)
check("ink: displayed trail has at most 13 prints and eight inward advances",
      And(newest-first+1 <= 13, idx/2 >= 0, idx/2 <= 8, newest-idx <= 12),
      newest >= 0, newest <= 17, idx >= first, idx <= newest)

# FanModel.previewPoint. Only the file square, the label reserve and the
# petal bodies are hit/occlusion bounds. Shadows, drips and springs are excluded.
x, y, w, h, t, a, b, r, d = Reals("direction_x direction_y inset_w inset_h root along across ring_radius distance")
check("wheel: raw drag point always clears its target", Or(x >= w, y >= h),
      x == 0, y == 0, w > 0, h > 0, counterexample=True)
check("wheel: compact card stays above the caption reserve", y + 28 < 38 - 33,
      y >= -44 - 13, y <= -44 + 13)
# In wide layouts a petal is 88 x 52.8 at 1.12 scale or smaller.
check("wheel: wide half extents include the chip and two points of gap",
      w*w + h*h <= 10000, w >= 0, w <= RealVal("79.28"), h >= 0, h <= RealVal("59.568"))
check("wheel: projection preserves squared length",
      (w*x+h*y)**2 + (w*y-h*x)**2 == w*w+h*h, x*x + y*y == 1)
# a and b are along and across the absolute pointer direction. The farthest
# padded card corner has squared norm (distance + a)^2 + b^2.
check("wheel: the outer limit leaves at least 166 points in the middle",
      t - a >= 166, r >= 268, a >= 0, a*a + b*b <= 10000, t >= 0, t*t + b*b == r*r)
check("wheel: padded card stays in the ring up to the computed limit",
      (d+a)**2 + b*b <= r*r, t*t + b*b == r*r, a >= 0, d >= 0, d <= t-a)
check("wheel: a petal center cannot be inside that padded card",
      Not(And(x < w, y < h)), x >= 0, y >= 0, w >= 0, h >= 0, x*x + y*y == r*r, w*w + h*h <= r*r)

# JPEG to PPM uses an exact, tightly packed three-byte row after an ASCII header.
w, h, x, y, c, offset = Ints("rgb_width rgb_height rgb_x rgb_y rgb_channel header")
rgb = [w > 0, h > 0, w*h <= 12000000, x >= 0, x < w, y >= 0, y < h, c >= 0, c <= 2,
       offset >= 1, offset <= 64]
end = offset + 3*w*h
address = offset + 3*(w*y + x) + c
check("WebP: three contiguous bytes per pixel fit after the PPM header",
      And(address >= offset, address < end, end <= 36000064), *rgb)

# Legacy video containers. Count one output per mapped input, independent of channel count.
tracks, channels = Ints("audio_tracks audio_channels")
old_tracks = low(tracks, 1)
check("legacy: first audio is sufficient", old_tracks == tracks, tracks >= 2, counterexample=True)
check("legacy: stereo encoder preserves channel count", low(channels, 2) == channels,
      channels == 6, counterexample=True)
chosen = If(channels > 2, channels, low(channels, 2))
check("legacy: surround PCM or mono/stereo retains channels", chosen == channels, channels >= 1)
embedded, sidecars, total = Ints("embedded_count sidecar_count source_count")
external = Bool("has_external_subtitles")
expected = If(external, sidecars, embedded)
check("legacy: an exclusive destination accounts for the whole source", expected == total,
      embedded >= 0, sidecars >= 0, If(external, embedded == 0, sidecars == 0),
      embedded + sidecars == total)
saved_tracks, saved_channels = Ints("saved_tracks saved_channels")
check("legacy: track count alone guarantees channel layout", saved_channels == channels,
      tracks == saved_tracks, tracks == 2, channels > 2, saved_channels == 2, counterexample=True)

# Engine.publish. Model a group with n distinct companion names, followed by the video.
# Each move is exclusive. Rollback assumes no outside mutation of already moved files,
# no volume error, and no crash. A group of renames is not a filesystem transaction.
n, k, j = Ints("companion_count moved_prefix member_index")
movie_free, sub_free = map(Bool, ("movie_free", "subtitle_free"))
check("publishing: independent numbering keeps a shared stem",
      If(movie_free, 1, 2) == If(sub_free, 1, 2), movie_free, Not(sub_free), counterexample=True)
prefix = [n >= 1, k >= 0, k <= n, j >= 0, j < n]
old, won = map(Bool, ("member_already_existed", "exclusive_rename_succeeded"))
owns = j < k
step = If(won, k + 1, k)
check("publishing: one more exclusive move extends only the claimed prefix",
      (j < step) == Or(owns, And(won, j == k)), *prefix, k < n)
check("publishing: restoring the last member shrinks exactly that prefix",
      And(k - 1 >= 0, k - 1 < k, (j < k-1) == And(owns, j != k-1)), *prefix, k > 0)
published = And(k == n, movie_free)
check("publishing: video implies ownership of each subtitle", Implies(published, And(owns, Not(old))),
      *prefix, Implies(owns, Not(old)))
check("publishing: skipping rollback leaves no orphaned files", Implies(Not(published), Not(owns)),
      *prefix, k == n, Not(movie_free), counterexample=True)

# One batch can run its FFprobe checks in parallel with a prior encode. Only acquisition
# under the batch's encoder lock can admit a non-copy job. Progress is checked separately.
workers, jobs, active = Ints("logical_cores clip_group occupied_encoders")
done, waiting, cancelled, copying = map(Bool, ("encode_returned", "media_pending", "cancel_seen", "stream_copy"))
width = low(4, high(1, workers - 2))
check("movie batch: bounded independent work", And(jobs >= 1, jobs <= 4, jobs <= workers),
      workers >= 1, jobs >= 1, jobs <= width)
remaining = active - If(done, 1, 0)
enter = And(waiting, Not(cancelled), Not(copying), remaining == 0)
current = remaining + If(enter, 1, 0)
lock_state = [active >= 0, active <= 1, Implies(done, active == 1)]
check("movie batch: one encoder and no new admission after observed cancellation",
      And(current >= 0, current <= 1, Implies(cancelled, current == remaining)), *lock_state)
check("movie batch: limiting group size alone serializes the encoders", jobs <= 1,
      workers >= 4, jobs >= 1, jobs <= width, counterexample=True)

# Sizes inside one private workspace, before publishing anything. Model exact file
# lengths within the representable range, with the sum taken over all subtitles.
original, movie, side = Ints("source_bytes video_bytes sidecar_bytes")
sizes = [original > 0, movie > 0, side >= 0, movie + side < 2**63, original < 2**63]
smaller = movie + side < original
check("compression: adding a subtitle cannot turn a rejected group into a saving",
      Implies(movie >= original, Not(smaller)), *sizes)
check("compression: comparing only the video suffices", Implies(movie < original, smaller),
      *sizes, counterexample=True)
