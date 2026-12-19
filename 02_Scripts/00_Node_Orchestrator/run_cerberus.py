r"""
run_cerberus.py -- top-level orchestrator (the 3-headed guardian).

ONE process, TWO phases:
  PHASE 1  refresh all 3 super nodes + GLOBAL GATE (run_supernode_refresh). Excel
           COM comes up and is torn down inside Phase 1.
  PHASE 2  on a GO only: a TWO-PHASE COMMIT publish. STAGE + validate all three PDW
           workbooks to temp siblings; PROMOTE (atomic os.replace) only if ALL three
           staged clean. Either the whole warehouse advances or none of it does --
           "no mixed-vintage warehouse" carried through to the publish layer.

Publish NOTHING unless the gate is GO and all three stage clean (except under
--publish-only, which skips the gate by design). The publishers are pure Python
(xlsxwriter write, openpyxl read-back; no Excel), so Phase 2 runs after Phase 1's
Excel session is gone.

Usage:
    py run_cerberus.py                  refresh + gate + (on GO) publish all three
    py run_cerberus.py --no-publish     refresh + gate only; never publishes (gate dry-run)
    py run_cerberus.py --publish-only   skip Phase 1 (no refresh, no Excel, no live gate)
                                        and publish the nodes as they sit on disk; the
                                        two-phase commit, round-trip validation and
                                        self-test still run. Use only when the nodes are
                                        already freshly refreshed and gate-clean.

Exit codes (bands left open for growth -- 60/70/... if ever needed):
    0   GO + all 3 staged, validated, PROMOTED            warehouse fully advanced
    10  Phase 1 preflight (node missing / already open)   PDW untouched
    20  Phase 1 refresh error (COM / timeout / query)     PDW untouched
    30  GATE HELD (>=1 checksum != 1 / unreadable)         PDW untouched
    40  publish refused (self-test / dest locked /         PDW untouched
        a publisher failed to stage+validate)
    50  PARTIAL PROMOTE -- a promote failed mid-loop;      DANGER: may be split,
        warehouse may be mixed-vintage, reconcile manually
"""
import os
import sys
import time
import traceback
from datetime import datetime

THIS_DIR = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, THIS_DIR)
import paths
import run_supernode_refresh as phase1
import publish
import publish_col

# Single source of truth: the passthrough jobs + their dests come straight from
# publish.JOBS, so a future 4th node added there auto-extends BOTH staging and the
# writability pre-check. CoLF is derived and staged separately (not in publish.JOBS).
PASSTHRU_JOBS = list(publish.JOBS)               # REVENUE, PIPELINE
DESTS = {k: publish.JOBS[k][1] for k in PASSTHRU_JOBS}
DESTS["COL"] = paths.PDW_COL

# Phase-2 single-instance lock (one run_cerberus may publish at a time). A lock older
# than _LOCK_STALE_SECS is a crashed-run orphan and is stolen on acquire, so a crash
# can never block the unattended publish.
_LOCK_PATH = os.path.join(paths.PDW_ROOT, "_cerberus_publish.lock")
_LOCK_STALE_SECS = 3600          # a full run takes minutes; 1h old is unambiguously stale


def _phase1_code_to_cerberus(code):
    """Map a Phase-1 exit code into the orchestrator's band."""
    if code in (10, 11):
        return 10
    if code in (20, 22, 24):
        return 20
    if code == 25:
        return 30                 # all refreshed, a checksum held -> the gate doing its job
    return 20                     # any other non-zero -> treat as a refresh/COM error


def _dest_writable(dest):
    """Heuristic: can we overwrite this dest right now? A PDW file OPEN in Excel holds
    a write lock, so opening it for append raises -> os.replace would also fail. We test
    BEFORE promoting anything, so an open file becomes a clean 'close it and re-run'
    refusal (nothing published) instead of a mid-loop partial promote."""
    if not os.path.exists(dest):
        return True
    try:
        with open(dest, "a+b"):
            return True
    except OSError:
        return False


def _discard(tmps):
    for t in tmps:
        try:
            if t and os.path.exists(t):
                os.remove(t)
        except OSError:
            pass


def _sweep_pid_temps():
    """Remove any _staging_<this pid>_ sibling still on disk. A successful promote
    already consumed its temp (os.replace), so anything left is an un-promoted or
    raised-mid-stage orphan. PID-scoped -> never touches another run's temps. Runs in
    a finally, so it catches the raise-before-append / swallowed-remove leak routes."""
    for d in DESTS.values():
        _discard([publish._tmp_sibling(d)])


def _acquire_publish_lock():
    """O_EXCL lock in PDW_ROOT so two run_cerberus cannot publish at once. Returns an fd
    (we own it -> release in finally), 'HELD' (a live peer holds it -> refuse), or None
    (couldn't create one -> proceed WITHOUT a lock; optional hardening must never block a
    legit publish). A lock older than _LOCK_STALE_SECS is a crashed-run orphan -> steal it."""
    for _ in range(2):
        try:
            fd = os.open(_LOCK_PATH, os.O_CREAT | os.O_EXCL | os.O_WRONLY)
            os.write(fd, f"pid {os.getpid()} @ {datetime.now():%Y-%m-%d %H:%M:%S}".encode())
            return fd
        except FileExistsError:
            try:
                age = time.time() - os.path.getmtime(_LOCK_PATH)
            except OSError:
                return "HELD"
            if age > _LOCK_STALE_SECS:
                print(f"  (stealing a stale publish lock, age {age/60:.0f} min "
                      f"-- a prior run crashed mid-publish)")
                try:
                    os.remove(_LOCK_PATH)
                except OSError:
                    return "HELD"
                continue          # retry the O_EXCL create
            return "HELD"
        except OSError:
            return None           # cannot create a lock -> run lock-free, never block
    return None


def _release_publish_lock(lock):
    if not isinstance(lock, int):        # 'HELD' / None -> we never owned it
        return
    try:
        os.close(lock)
    except OSError:
        pass
    try:
        os.remove(_LOCK_PATH)
    except OSError:
        pass


def _print_hold(results):
    for r in results:
        tag = "GO  " if r["status"] == "GO" else "HOLD"
        gate = "-" if r.get("checksum") is None else str(r["checksum"])
        extra = "" if r["status"] == "GO" else f"   <-- {r.get('error') or r['status']}"
        print(f"    {r['label']:14} {tag}  gate={gate}{extra}")
    print("  -> Fix the HOLD node(s) and re-run. Clean nodes saved their own fresh state.")


def _fmt(sec):
    m, s = divmod(int(round(sec)), 60)
    return f"{sec:7.1f}s" + (f"  ({m}m {s:02d}s)" if sec >= 60 else "")


def _print_timing_report(timings, p1_results, total):
    print("\n" + "#" * 72)
    print("  TIMING REPORT  (how long each task took, this run)")
    print("#" * 72)
    if p1_results:
        print("  PHASE 1  refresh + global gate")
        for r in p1_results:
            gate = "-" if r.get("checksum") is None else str(r["checksum"])
            print(f"    {r['label']:16} {r['status']:13} gate={gate:3} {r['elapsed']:7.1f}s")
    if "Phase 1 total" in timings:
        print(f"    {'Phase 1 total':34} {_fmt(timings['Phase 1 total'])}")
    p2 = [(k, v) for k, v in timings.items() if k != "Phase 1 total"]
    if p2:
        print("  PHASE 2  two-phase PDW publish")
        for k, v in p2:
            print(f"    {k:34} {_fmt(v)}")
    print("  " + "-" * 66)
    print(f"  {'END TO END':34} {_fmt(total)}")
    print("#" * 72)


def main(no_publish=False, publish_only=False):
    t_start = time.perf_counter()
    timings = {}            # task label -> seconds (Phase 2 steps + Phase 1 total)
    p1h = {"results": []}   # Phase 1 per-node detail (each result carries its own .elapsed)
    try:
        return _main_impl(no_publish, publish_only, timings, p1h)
    finally:
        _print_timing_report(timings, p1h["results"], time.perf_counter() - t_start)


def _main_impl(no_publish, publish_only, timings, p1h):
    print("#" * 72)
    print("  CERBERUS  --  super-node refresh + GLOBAL GATE + two-phase PDW publish")
    print(f"  started: {datetime.now():%Y-%m-%d %H:%M:%S}")
    print("#" * 72)

    if publish_only:
        # Skip Phase 1 (refresh + Excel/COM + live gate) and publish the nodes AS THEY
        # SIT ON DISK. Use ONLY when the nodes are already freshly refreshed and gate-
        # clean (e.g. re-publishing after a publisher-code change, no data change). The
        # two-phase commit, the round-trip validation, and the CoLF self-test all still
        # run -- only the refresh and the live gate are skipped. No Excel is launched.
        print("\n" + "=" * 72)
        print("  --publish-only: SKIPPING Phase 1 (no refresh, no Excel, no live gate).")
        print("  Publishing the nodes as they sit on disk. Two-phase commit + round-trip")
        print("  validation + self-test still enforced.")
        print("=" * 72)
    else:
        # ---------- PHASE 1: refresh + global gate ----------
        _t = time.perf_counter()
        p1 = phase1.run_phase1(preflight_only=False)
        timings["Phase 1 total"] = time.perf_counter() - _t
        p1h["results"] = p1["results"]
        if not p1["go"]:
            code = _phase1_code_to_cerberus(p1["code"])
            print("\n" + "#" * 72)
            label = "GATE HELD" if code == 30 else f"PHASE 1 HALT (exit {code})"
            print(f"  {label} -- NO PUBLISH. All 3 PDW files UNCHANGED.")
            if p1["results"]:
                _print_hold(p1["results"])
            print("#" * 72)
            return code

        print("\n" + "=" * 72)
        print("  GATE PASS -- cleared to publish (two-phase commit: stage all, then promote all)")
        print("=" * 72)
        if no_publish:
            print("  --no-publish: gate dry-run only; nothing staged or promoted.")
            return 0

    # ---------- PHASE-2 single-instance lock (defends the no-split invariant) ----------
    lock = _acquire_publish_lock()
    if lock == "HELD":
        print(f"  PUBLISH REFUSED: another run_cerberus holds the publish lock "
              f"({_LOCK_PATH}). Nothing touched; re-run when it finishes.")
        return 40

    try:
        # ---------- PUBLISH PREAMBLE: self-test + writability ----------
        ok, lines = publish_col.run_selftest()
        print("  CoLF Threat-A self-test:")
        for ln in lines:
            print(f"    {ln}")
        if not ok:
            print("  PUBLISH REFUSED: CoLF self-test failed (code regression). Nothing published.")
            return 40

        locked = [name for name, d in DESTS.items() if not _dest_writable(d)]
        if locked:
            print(f"  PUBLISH REFUSED: destination(s) open/locked: {locked}. "
                  f"Close them in Excel and re-run. Nothing published.")
            return 40

        # ---------- STAGE-ALL (run-all; collect every failure) ----------
        node_col = publish_col.NODE_PATH["DN_HRIS_CoLF"]
        staged = []    # dict(name, tmp, dest, ok, failures)
        try:
            for job in PASSTHRU_JOBS:
                print("\n")
                _t = time.perf_counter()
                r = publish.stage_and_validate(job, verbose=True)
                timings[f"{job} stage+validate"] = time.perf_counter() - _t
                staged.append(dict(name=job, tmp=r["tmp"], dest=r["dest"],
                                   ok=r["ok"], failures=r["failures"]))
            print("\n")
            _t = time.perf_counter()
            c = publish_col.stage_and_validate_col(node_col, paths.PDW_COL, verbose=True)
            timings["COL stage+validate"] = time.perf_counter() - _t
            staged.append(dict(name="COL", tmp=c["tmp"], dest=paths.PDW_COL,
                               ok=c["ok"], failures=c["failures"]))
        except Exception as e:
            traceback.print_exc()
            _discard([s.get("tmp") for s in staged])
            print(f"\n  PUBLISH REFUSED: staging raised {type(e).__name__}: {e}. Nothing published.")
            return 40

        bad = [s for s in staged if not s["ok"]]
        if bad:
            _discard([s["tmp"] for s in staged if s["ok"]])
            print("\n" + "#" * 72)
            print("  PUBLISH REFUSED -- a publisher failed to stage+validate. Nothing promoted.")
            for s in bad:
                print(f"  - {s['name']}: {'; '.join(s['failures'][:3])}")
            print("  All 3 PDW files UNCHANGED.")
            print("#" * 72)
            return 40

        # ---------- PROMOTE-ALL (reached only when all 3 staged clean) ----------
        print("\n" + "=" * 72)
        print("  ALL 3 STAGED + VALIDATED  ->  promoting (atomic os.replace each)")
        print("=" * 72)
        _t = time.perf_counter()
        promoted = []
        for s in staged:
            try:
                os.replace(s["tmp"], s["dest"])
                promoted.append(s["name"])
                print(f"  promoted {s['name']:9} -> {os.path.basename(s['dest'])}")
            except OSError as e:
                not_promoted = [x["name"] for x in staged if x["name"] not in promoted]
                _discard([x["tmp"] for x in staged if x["name"] not in promoted])
                if not promoted:
                    # os.replace is ATOMIC: a first-file failure advanced NOTHING, so the
                    # warehouse is wholly intact -> a clean refuse (40), NOT a split (50).
                    print("\n" + "#" * 72)
                    print(f"  PUBLISH REFUSED: {s['name']} dest locked at promote ({e}).")
                    print("  Nothing promoted; all 3 PDW files UNCHANGED. Close it and re-run.")
                    print("#" * 72)
                    return 40
                print("\n" + "!" * 72)
                print(f"  PARTIAL PROMOTE FAILURE on {s['name']}: {e}")
                print(f"  Promoted this run: {promoted}.  NOT promoted: {not_promoted}.")
                print("  The warehouse MAY BE SPLIT (mixed vintage) -- reconcile manually, then")
                print("  re-run once the lock clears. Un-promoted staged temp(s) discarded.")
                print("!" * 72)
                return 50

        timings["promote-all"] = time.perf_counter() - _t
        print("\n" + "#" * 72)
        print(f"  CERBERUS COMPLETE -- gate PASS, all 3 PDW files advanced together: {promoted}")
        print("#" * 72)
        return 0
    finally:
        _sweep_pid_temps()              # reap any raised/un-promoted _staging_<pid>_ orphan
        _release_publish_lock(lock)


if __name__ == "__main__":
    sys.exit(main(no_publish="--no-publish" in sys.argv,
                  publish_only="--publish-only" in sys.argv))
