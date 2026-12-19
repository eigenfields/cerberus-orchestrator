r"""
Super-Node Refresh orchestrator (Phase 1 of the two-phase publisher).

WHAT IT DOES: refresh all three super nodes (DN_NS_AB_REV, DN_HS_PLMD,
DN_HRIS_CoLF), verify each one's Power Query connections actually refreshed
(no silent yellow-triangle failures), recalc + save each node, read each node's
checksum gate cell, and apply a GLOBAL gate: the warehouse is cleared to publish
ONLY if all three refreshed clean AND all three gate cells read 1. This is the
"no mixed-vintage warehouse" rule -- Phase 2 (the publisher) runs only
on a GO.

RUN-ALL, NOT HALT-ON-FIRST: the three nodes are independent, so a failure in one
must not stop the other two from refreshing and saving their own fresh state.
Every node is processed; the gate (not the refresh) is what blocks the publish.
A node that fails its refresh is left OPEN in Excel for triage and is NOT saved.

NO VBA, NO STAGING DRIVE: the super nodes are .xlsx with no macros, and each is
touched exactly once (open -> refresh -> calc -> save -> close) through a
fully-authenticated Excel. This mirrors the Model Orchestrator's pattern.

LIB REUSE: open_excel / refresh_all_and_wait / is_workbook_open /
close_attach_anchor / attach_running_excel come from the shared COM lib (one
COM module, no drifting copies). The workbook OPEN is deliberately local
(_open_writable): the lib's open_workbook() calls excel.Quit() on its read-only
branch, which is session-fatal in attach mode. _open_writable does the same
write verify and never quits anything.

Usage:
    py run_supernode_refresh.py               full run (Excel launches if needed)
    py run_supernode_refresh.py --preflight   checks only; never launches Excel

Exit codes:
    0  GATE PASS  -- all three clean + gate==1; cleared for the Phase-2 publish
    10 preflight  -- a node workbook is missing
    11 preflight  -- a node is already open in Excel (never save over eyes-on work)
    20 COM        -- could not acquire Excel / unexpected COM failure
    22 timeout    -- a node's refresh did not complete in time
    24 GATE HOLD  -- at least one node's query refresh FAILED (yellow triangle)
    25 GATE HOLD  -- all refreshed, but at least one checksum != 1 (or unreadable)
"""

import os
import sys
import time
import traceback
from datetime import datetime

VISIBLE = False
REFRESH_TIMEOUT = 600          # per-node cap on refresh completion (lib default)
INTER_NODE_DELAY = 30          # OneDrive sync-settle between nodes (no staging drive);
                               # deliberately generous to avoid any COM/auth contention
                               # on the shared FP&A tree.
NODE_RETRY_ATTEMPTS = 2        # coarse net: re-run a WHOLE node once if a momentary
NODE_RETRY_SETTLE = 30         # 'server busy' HRESULT survives the per-call retries.

THIS_DIR = os.path.dirname(os.path.abspath(__file__))
# This orchestrator lives INSIDE 00_Node_Orchestrator, so the COM lib is
# a LOCAL package (./lib/excel_com.py) -- no absolute path needed. THIS_DIR on
# sys.path resolves both the flat paths.py and the lib/ package.
sys.path.insert(0, THIS_DIR)

import paths
from lib.excel_com import (
    open_excel, refresh_all_and_wait, is_workbook_open,
    close_attach_anchor, attach_running_excel,
    RefreshTimeout, QueryRefreshError,
    com_retry, is_retryable_com_error, hresult_name,
)

from pywintypes import com_error
from openpyxl import load_workbook

XL_READ_WRITE = 2  # xlReadWrite for Workbook.ChangeFileAccess


class SupernodeRefreshError(Exception):
    """Unexpected, non-node-local failure (acquisition, etc.)."""


# --------------------------------------------------------------------------
# Excel workbook open (attach-aware; no Quit branch -- see the lib-reuse note)
# --------------------------------------------------------------------------
def _open_writable(excel, path):
    """Open write-verified: ask for write mode, upgrade a read-only downgrade via
    ChangeFileAccess, and if still read-only close ONLY our workbook and raise.
    This guards against a save that reports success but never persists.
    Never calls excel.Quit()."""
    wb = com_retry(
        lambda: excel.Workbooks.Open(
            path,
            UpdateLinks=0,              # deterministic: no legacy-link prompts
            ReadOnly=False,
            IgnoreReadOnlyRecommended=True,
        ),
        desc=f"Workbooks.Open({os.path.basename(path)})",
    )
    if wb.ReadOnly:
        try:
            com_retry(lambda: wb.ChangeFileAccess(Mode=XL_READ_WRITE, Notify=False),
                      desc=f"ChangeFileAccess({wb.Name})")
        except com_error:
            pass
    if wb.ReadOnly:
        name = wb.Name
        try:
            wb.Close(SaveChanges=False)
        except com_error:
            pass
        raise SupernodeRefreshError(
            f"'{name}' opened READ-ONLY despite an explicit write request and the "
            f"upgrade failed. Likely an OneDrive coauthoring lock (pending sync) or "
            f"an orphaned EXCEL.EXE holding the file. Check Task Manager + OneDrive "
            f"sync state, then re-run."
        )
    return wb


def _safe_close_node(excel, name):
    """Best-effort close of a node workbook by name before a node-level retry,
    so a partially-opened node is not leaked into the next attempt."""
    try:
        for wb in list(excel.Workbooks):
            if wb.Name == name:
                try:
                    wb.Close(SaveChanges=False)
                except com_error:
                    pass
    except com_error:
        pass


# --------------------------------------------------------------------------
# Per-node processing (run-all: returns a result, never raises for a node-level
# refresh/checksum failure; only an unexpected error propagates)
# --------------------------------------------------------------------------
def _process_node(excel, label, path, gate_sheet, gate_cell):
    """One node: open -> refresh (verified) -> calc -> save -> read gate -> close.

    Returns a result dict:
      status: GO | QUERY_FAIL | TIMEOUT | GATE_FAIL | GATE_UNREADABLE | ALREADY_OPEN
      checksum: the gate cell value (int) or None
      elapsed, error, failures (query failures list, when QUERY_FAIL)
      left_open: True if the workbook was left open for triage
    """
    name = os.path.basename(path)
    if is_workbook_open(excel, name):
        return dict(label=label, status="ALREADY_OPEN", checksum=None,
                    elapsed=0.0, error="already open in Excel", left_open=False)

    t0 = time.time()
    wb = _open_writable(excel, path)

    # --- refresh (synchronous, raises on any failed query) ---
    try:
        refresh_all_and_wait(wb, timeout_seconds=REFRESH_TIMEOUT)
    except QueryRefreshError as e:
        try:
            excel.Visible = True            # surface for triage
        except com_error:
            pass
        return dict(label=label, status="QUERY_FAIL", checksum=None,
                    elapsed=time.time() - t0, error=str(e),
                    failures=list(e.failures), left_open=True)
    except RefreshTimeout as e:
        try:
            excel.Visible = True
        except com_error:
            pass
        return dict(label=label, status="TIMEOUT", checksum=None,
                    elapsed=time.time() - t0, error=str(e), left_open=True)

    # --- refresh clean -> FULL recalc, save, read the gate, close ---
    try:
        com_retry(excel.CalculateUntilAsyncQueriesDone,
                  desc=f"{label}: CalculateUntilAsyncQueriesDone")
    except com_error:
        pass                                # belt only; refresh already polled
    # CalculateFullRebuild (Ctrl+Alt+Shift+F9), NOT a plain .Calculate: a normal
    # recalc does NOT reliably re-materialize DYNAMIC-ARRAY SPILLS in a headless
    # (Visible=False) session, so a gate cell that counts a spilled range
    # can read short and trip a FALSE gate fail
    # even when the node is clean. A full rebuild forces every spill to settle
    # BEFORE we save and read the gate, and it hardens all three node gates.
    com_retry(excel.CalculateFullRebuild, desc=f"{label}: CalculateFullRebuild")

    com_retry(wb.Save, desc=f"{label}: Save")

    gate_val = None
    try:
        raw = com_retry(lambda: wb.Worksheets(gate_sheet).Range(gate_cell).Value,
                        desc=f"{label}: read gate {gate_sheet}!{gate_cell}")
        if isinstance(raw, bool):           # Excel TRUE/FALSE would coerce oddly
            gate_val = 1 if raw else 0
        elif isinstance(raw, (int, float)):
            gate_val = int(round(raw))
    except com_error:
        gate_val = None

    com_retry(lambda: wb.Close(SaveChanges=False),
              desc=f"{label}: Close")         # already saved; deterministic close

    if gate_val is None:
        status = "GATE_UNREADABLE"
    elif gate_val == 1:
        status = "GO"
    else:
        status = "GATE_FAIL"
    return dict(label=label, status=status, checksum=gate_val,
                elapsed=time.time() - t0, error=None, left_open=False)


# --------------------------------------------------------------------------
# Pre-flight + post-run validation (openpyxl read-only; never launches Excel)
# --------------------------------------------------------------------------
def preflight():
    """Node presence + already-open guard (ROT-free peek; launches nothing)."""
    failures = []
    for label, path, _s, _c in paths.SUPER_NODES:
        if os.path.exists(path):
            print(f"[pre  ] OK   node present  {label}")
        else:
            failures.append(f"node workbook missing: {label} at {path}")

    excel = attach_running_excel()
    if excel is not None:
        open_now = [os.path.basename(p) for _l, p, _s, _c in paths.SUPER_NODES
                    if is_workbook_open(excel, os.path.basename(p))]
        for name in open_now:
            failures.append(f"node already open in Excel: {name} -- close it first")
        if not open_now:
            print("[pre  ] OK   Excel running; no super node open in it")
    else:
        print("[pre  ] OK   no Excel session with a workbook open")
    return failures


def validate_saved(results, chain_start):
    """For each GO node, openpyxl-confirm the save persisted (mtime advanced past
    the run -- the anti-silent-save oracle), the cached gate value is 1, and the
    expected tables are present. Returns a list of failure strings."""
    failures = []
    by_label = {r["label"]: r for r in results}
    for label, path, gate_sheet, gate_cell in paths.SUPER_NODES:
        r = by_label.get(label)
        if not r or r["status"] != "GO":
            continue
        try:
            mtime = os.path.getmtime(path)
            if mtime < chain_start - 1:
                failures.append(f"{label}: file mtime predates the run -- the save "
                                f"did not persist to disk (silent-save class)")
            # NOT read_only: openpyxl's ReadOnlyWorksheet has no .tables attr, so
            # read_only=True would AttributeError on the table scan below (and the
            # table metadata would be absent anyway). data_only still gives cached
            # cell values. The files are small; a non-streaming load 3x per GO run is cheap.
            wb = load_workbook(path, read_only=False, data_only=True)
            try:
                present_tables = {t for ws in wb.worksheets for t in ws.tables}
                for tbl in paths.EXPECTED_TABLES.get(label, []):
                    if tbl not in present_tables:
                        failures.append(f"{label}: expected table '{tbl}' missing")
                cached = wb[gate_sheet][gate_cell].value
            finally:
                wb.close()
            if cached != 1:
                failures.append(f"{label}: saved gate {gate_cell} cached value is "
                                f"{cached!r}, not 1 -- the passing state did not persist")
            else:
                print(f"[valid] OK   {label}: saved, gate {gate_cell}=1, tables present")
        except Exception as e:
            failures.append(f"{label}: validation read failed -- {type(e).__name__}: {e}")
    return failures


# --------------------------------------------------------------------------
def _exit_code_for_hold(results):
    statuses = {r["status"] for r in results}
    if "ALREADY_OPEN" in statuses:
        return 11
    if "QUERY_FAIL" in statuses:
        return 24
    if "TIMEOUT" in statuses:
        return 22
    if "ERROR" in statuses:
        return 20            # unexpected per-node COM/open/save failure
    # GATE_FAIL / GATE_UNREADABLE
    return 25


def _print_summary(results):
    print("-" * 70)
    print(f"  {'NODE':16} {'STATUS':16} {'GATE':6} {'TIME':>8}")
    for r in results:
        gate = "-" if r["checksum"] is None else str(r["checksum"])
        print(f"  {r['label']:16} {r['status']:16} {gate:6} {r['elapsed']:>7.1f}s")
    print("-" * 70)


def run_phase1(preflight_only=False):
    """Refresh + global gate. Returns dict(code, go, results). `go` is True only on a
    clean GATE PASS; `results` is the per-node list (empty if we aborted at preflight
    or Excel acquisition). The top-level orchestrator reads this; main() returns code."""
    print("=" * 70)
    print("  SUPER-NODE REFRESH + GLOBAL GATE  (Phase 1)")
    print("  AB_REV + PLMD + CoLF -> refresh/verify/save -> global gate")
    print("=" * 70)
    print(f"Visible: {VISIBLE}   anchor: {paths.ATTACH_ANCHOR}")
    print(f"started: {datetime.now():%Y-%m-%d %H:%M:%S}")
    print("-" * 70)

    failures = preflight()
    if failures:
        print("\nABORT: pre-flight failed.")
        for f in failures:
            print(f"  - {f}")
        code = 11 if any("already open" in f for f in failures) else 10
        return dict(code=code, go=False, results=[])
    if preflight_only:
        print("\nPre-flight PASSED (checks only -- no Excel launched, nothing refreshed).")
        return dict(code=0, go=False, results=[])

    chain_start = time.time()
    try:
        excel, acq = open_excel(visible=VISIBLE, anchor_path=paths.ATTACH_ANCHOR,
                                return_info=True)
    except Exception as e:
        print(f"\nHALT: could not acquire Excel: {type(e).__name__}: {e}")
        traceback.print_exc()
        return dict(code=20, go=False, results=[])

    we_spawned = acq["owned"]
    close_attach_anchor(excel)              # anchor is not a target; drop it now
    print(f"[excel] {'spawned' if we_spawned else 'attached to'} Excel pid "
          f"{acq['pid']} via {acq['via']}")

    # Snappier, quieter Excel for headless automation (DisplayAlerts is already
    # off in open_excel). Scoped to this runner's session; restored in finally
    # only if we attached to a session we did not spawn.
    for _prop, _val in (("ScreenUpdating", False), ("EnableEvents", False)):
        try:
            setattr(excel, _prop, _val)
        except com_error:
            pass

    results = []
    any_left_open = False
    try:
        for i, (label, path, gate_sheet, gate_cell) in enumerate(paths.SUPER_NODES):
            if i > 0 and INTER_NODE_DELAY:
                time.sleep(INTER_NODE_DELAY)
            print(f"[node ] {label}: refresh -> calc -> save -> gate...")
            r = None
            for node_try in range(1, NODE_RETRY_ATTEMPTS + 1):
                try:
                    r = _process_node(excel, label, path, gate_sheet, gate_cell)
                    break
                except com_error as e:
                    # Coarse net: a momentary 'server busy' that outlasted the
                    # per-call retries inside _process_node. Re-run the WHOLE node
                    # once after a longer settle. (A non-retryable com_error, or
                    # any other exception, is a real failure -> record ERROR.)
                    hr = e.args[0] if e.args else None
                    if is_retryable_com_error(e) and node_try < NODE_RETRY_ATTEMPTS:
                        print(f"[node ] {label}: {hresult_name(hr)} survived per-call "
                              f"retries; settling {NODE_RETRY_SETTLE}s, then re-running "
                              f"the whole node (attempt {node_try + 1}/{NODE_RETRY_ATTEMPTS})")
                        _safe_close_node(excel, os.path.basename(path))
                        time.sleep(NODE_RETRY_SETTLE)
                        continue
                    try:
                        excel.Visible = True
                    except com_error:
                        pass
                    r = dict(label=label, status="ERROR", checksum=None, elapsed=0.0,
                             error=f"{type(e).__name__} ({hresult_name(hr)}): {e}",
                             left_open=True)
                    break
                except Exception as e:
                    # Unexpected non-COM failure (e.g. read-only open). Record and
                    # keep going (run-all); leave Excel visible for triage.
                    try:
                        excel.Visible = True
                    except com_error:
                        pass
                    r = dict(label=label, status="ERROR", checksum=None,
                             elapsed=0.0, error=f"{type(e).__name__}: {e}", left_open=True)
                    break
            results.append(r)
            any_left_open = any_left_open or r.get("left_open", False)
            tail = "" if r["status"] == "GO" else f"  <-- {r.get('error') or r['status']}"
            print(f"[node ] {label}: {r['status']} in {r['elapsed']:.1f}s{tail}")
            if r["status"] == "QUERY_FAIL":
                for q_name, q_msg in r.get("failures", []):
                    print(f"          query failed: {q_name}: {q_msg}")
    finally:
        # Leave the user's session as found; only quit an Excel WE spawned, and
        # only when it holds no workbooks (never when a triage workbook is open).
        try:
            # Workbooks.Count==0 is ground truth: if any workbook (a triage node or
            # the user's own work) is open, Count>0 blocks the quit; if nothing is
            # open, quit the empty Excel we spawned. any_left_open is informational
            # only -- a read-only open error closes its own workbook, so the flag can
            # over-report "open" and must NOT gate the quit (would orphan an empty
            # self-spawned Excel).
            if we_spawned and excel.Workbooks.Count == 0:
                excel.Quit()
            elif not we_spawned:
                excel.DisplayAlerts = True
                excel.ScreenUpdating = True
                excel.EnableEvents = True
        except com_error:
            pass

    # --- GLOBAL GATE ---
    go = len(results) == len(paths.SUPER_NODES) and all(r["status"] == "GO" for r in results)
    _print_summary(results)

    if not go:
        print("\nGATE HOLD: the warehouse is NOT cleared to publish.")
        print("  Nothing will be published; clean nodes saved their own fresh state.")
        for r in results:
            if r["status"] != "GO":
                print(f"  - {r['label']}: {r['status']}"
                      + (f" ({r['error']})" if r.get("error") else ""))
        if any_left_open:
            print("  Failed node workbook(s) left OPEN in Excel for triage.")
        return dict(code=_exit_code_for_hold(results), go=False, results=results)

    # all GO -> confirm the saves actually persisted the passing state
    print("\n[valid] post-run validation (openpyxl, read-only)...")
    vfailures = validate_saved(results, chain_start)
    if vfailures:
        print("\nGATE HOLD: refresh passed but post-run validation failed.")
        for f in vfailures:
            print(f"  - {f}")
        return dict(code=25, go=False, results=results)

    total = time.time() - chain_start
    print()
    print("=" * 70)
    print(f"  GATE PASS in {total:.1f}s -- all three super nodes refreshed clean,")
    print(f"  saved, and gate==1. Cleared for the Phase-2 openpyxl publish.")
    print("=" * 70)
    return dict(code=0, go=True, results=results)


def main(preflight_only=False):
    return run_phase1(preflight_only=preflight_only)["code"]


if __name__ == "__main__":
    sys.exit(main(preflight_only="--preflight" in sys.argv))
