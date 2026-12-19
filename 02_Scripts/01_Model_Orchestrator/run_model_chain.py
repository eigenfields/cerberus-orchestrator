r"""
Model chain orchestrator: refresh -> calculate -> save -> close, in dependency
order, for the two model workbooks (Revenue_Forecast + the consolidated
HLV_CIS_Roll-Up.xlsx).

WHY NO STAGING DRIVE: a staging drive only earns its keep when a chain runs
REPEATED publishes against one OneDrive workbook, which hits SharePoint
coauthoring contention. This chain touches each
workbook exactly ONCE (open -> RefreshAll -> calculate -> save -> close) through
a fully-authenticated Excel (shell-launch + window-handle attach, the load-bearing auth fix
in 00_Node_Orchestrator/lib/excel_com.py), so there is nothing to stage. A
defensive delay between files lets Office/OneDrive settle instead.

WHY THE ORDER IS LOAD-BEARING: the Roll-Up's "Horizon" Power Query reads
Revenue_Forecast.xlsm FROM DISK (Get Data -> From Workbook), so the model must be
refreshed, calculated and SAVED before the Roll-Up refreshes. The model itself
derives GL_LMC at I&D!C7 as =MAX(GL_Actuals[Period]) -- refresh the model and the
whole horizon cascades with zero hand-typed dates.

IDEMPOTENCY / SAFETY: every query in both workbooks reads LOCAL files only
(NetSuite saved-search CSV exports + the PDW workbooks + the model
itself; no live NetSuite, no web
calls, no credentials). Re-running the chain without new source files reproduces
the same numbers. There is no rollback because none is needed: a failed file is
left OPEN and VISIBLE for triage, files already processed are saved-and-valid,
files not yet reached are untouched.

THE ALREADY-OPEN GUARD: these are the finance team's eyes-on close files. If any
target workbook is already open in Excel, the chain ABORTS BY NAME before
touching anything -- saving over a half-edited interactive session is the worst
possible failure mode, so it is made impossible rather than unlikely.

NOTE ON lib REUSE: open_excel / refresh_all_and_wait / is_workbook_open are
imported from the Node Orchestrator's lib (one battle-tested COM module, no
drifting copies). The workbook OPEN logic is deliberately local: the lib's
open_workbook() calls excel.Quit() on its read-only failure path -- correct for
a fresh-instance protocol, but in attach mode it would kill
the user's whole Excel session. _open_writable() below does the same write-mode
verification and never quits anything.

Usage:
    py run_model_chain.py               full chain (Excel launches if needed)
    py run_model_chain.py --preflight   checks only: paths + sources + nothing
                                        already open. Never launches Excel.

Exit codes: 0 pass · 10 preflight (missing files) · 11 target already open in
Excel · 20 COM/refresh failure · 22 refresh timeout · 24 a query failed to
refresh · 30 post-run validation.
"""

import os
import sys
import time
import traceback
from datetime import datetime

VISIBLE = False
INTER_FILE_DELAY = 20   # seconds between files (15-20s lets Office /
                        # OneDrive auth + coauthoring state settle between opens)
REFRESH_TIMEOUT = 600   # per-file cap on RefreshAll completion (lib default)
FILE_RETRY_ATTEMPTS = 2 # coarse net: re-run a WHOLE file once if a momentary
FILE_RETRY_SETTLE = 30  # 'server busy' HRESULT outlives the per-call com_retry.

THIS_DIR = os.path.dirname(os.path.abspath(__file__))
NODE_ORCH_DIR = os.path.join(os.path.dirname(THIS_DIR), "00_Node_Orchestrator")
# ORDER MATTERS: THIS_DIR must be inserted LAST so it sits at sys.path[0] and wins
# for `import paths`. 00_Node_Orchestrator ALSO carries a flat paths.py, which
# would otherwise shadow this package's own paths.py. NODE_ORCH_DIR stays on the
# path for `from lib.excel_com`.
sys.path.insert(0, NODE_ORCH_DIR)
sys.path.insert(0, THIS_DIR)

import paths
from lib.excel_com import (open_excel, refresh_all_and_wait, is_workbook_open,
                           RefreshTimeout, QueryRefreshError, attach_running_excel,
                           close_attach_anchor, com_retry, is_retryable_com_error,
                           hresult_name)

import pythoncom
import win32com.client
from pywintypes import com_error
from openpyxl import load_workbook

XL_READ_WRITE = 2   # xlReadWrite for Workbook.ChangeFileAccess


class ModelChainFailure(Exception):
    """Raised when a model refresh cannot proceed or complete safely."""


# --------------------------------------------------------------------------
# Excel session helpers (attach-aware -- see the lib-reuse note in the docstring)
# --------------------------------------------------------------------------
def _open_targets_in(excel):
    """Names of chain targets currently open in the given Excel session."""
    open_names = []
    for _label, path in paths.MODEL_CHAIN:
        name = os.path.basename(path)
        if is_workbook_open(excel, name):
            open_names.append(name)
    return open_names


def _open_writable(excel, path):
    """Open a workbook write-verified (the lib's defense-in-depth, re-implemented
    WITHOUT the excel.Quit() failure branch): ask for write mode, upgrade a
    read-only downgrade via ChangeFileAccess, and if still read-only close ONLY
    our workbook and raise -- the risk is a save that reports success but never
    persists."""
    wb = com_retry(
        lambda: excel.Workbooks.Open(
            path,
            UpdateLinks=0,             # deterministic: no legacy-link prompts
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
        raise ModelChainFailure(
            f"'{name}' opened READ-ONLY despite an explicit write request and the "
            f"upgrade failed. Likely an OneDrive coauthoring lock (pending sync) or "
            f"an orphaned EXCEL.EXE holding the file. Check Task Manager + OneDrive "
            f"sync state, then re-run."
        )
    return wb


def _safe_close(excel, name):
    """Best-effort close of a model workbook by name before a whole-file retry,
    so a partially-opened file is not leaked into the next attempt."""
    try:
        for wb in list(excel.Workbooks):
            if wb.Name == name:
                try:
                    wb.Close(SaveChanges=False)
                except com_error:
                    pass
    except com_error:
        pass


def _save_verified(wb, path, label, attempts=5, settle=6.0):
    """Save the workbook and VERIFY it actually landed on disk. Guards the two
    OneDrive coauthoring failure modes a plain wb.Save() cannot:
      (1) Save() RAISES 'Document not saved' (0x800A03EC) -- a transient folder lock;
      (2) Save() RETURNS success but the file never changes on disk -- the silent
          fake-pass (OneDrive accepted the call but never committed the write).
    We force wb.Saved=False so Excel actually re-writes (a fake-passed save leaves
    Excel thinking the book is clean), save, then confirm the on-disk mtime advanced.
    Only a save that BOTH returns AND lands on disk counts; otherwise settle and
    retry, and fail LOUD if it never persists -- never a fake pass."""
    last = None
    for attempt in range(1, attempts + 1):
        try:
            wb.Saved = False            # defeat the 'already saved' fake-pass state
        except com_error:
            pass
        t0 = time.time()
        try:
            com_retry(wb.Save, desc=f"{label}: Save {attempt}/{attempts}")
            if os.path.getmtime(path) >= t0 - 2:
                if attempt > 1:
                    print(f"[save ] {label}: persisted on attempt {attempt}.")
                return
            last = "Save() returned but the file did not change on disk (silent fake-pass)"
        except com_error as e:
            last = f"Save raised: {e}"
        if attempt < attempts:
            print(f"[save ] {label}: {last}; settling {settle:.0f}s, re-saving "
                  f"(attempt {attempt + 1}/{attempts})...")
            time.sleep(settle)
    raise ModelChainFailure(
        f"'{os.path.basename(path)}' failed to persist after {attempts} save attempts "
        f"{settle:.0f}s apart. Last: {last}. Almost certainly a OneDrive coauthoring "
        f"lock or pending sync on its folder -- let OneDrive finish, then re-run.")


def _process_model(excel, label, path):
    """One file: open -> refresh (waited) -> calculate -> save -> close.
    On failure the workbook is left OPEN and Excel made VISIBLE for triage."""
    name = os.path.basename(path)
    if is_workbook_open(excel, name):
        raise ModelChainFailure(
            f"'{name}' is already open in Excel -- close it and re-run. The chain "
            f"never saves over an interactive session of an eyes-on close file.")
    print(f"[model] {label}: opening...")
    wb = _open_writable(excel, path)
    try:
        print(f"[model] {label}: RefreshAll (waiting for every connection)...")
        refresh_all_and_wait(wb, timeout_seconds=REFRESH_TIMEOUT)
        print(f"[model] {label}: calculating (full rebuild)...")
        try:
            com_retry(excel.CalculateUntilAsyncQueriesDone,
                      desc=f"{label}: CalculateUntilAsyncQueriesDone")
        except com_error:
            pass                        # belt only; refresh_all_and_wait already polled
        # CalculateFullRebuild (Ctrl+Alt+Shift+F9), NOT a plain .Calculate: a normal
        # recalc does NOT reliably re-materialize DYNAMIC-ARRAY SPILLS in a headless
        # (Visible=False) session, and the model uses dynamic arrays.
        # A full rebuild forces every spill to settle BEFORE the save.
        com_retry(excel.CalculateFullRebuild, desc=f"{label}: CalculateFullRebuild")
        print(f"[model] {label}: saving...")
        _save_verified(wb, path, label)
        com_retry(lambda: wb.Close(SaveChanges=False),  # already saved; deterministic
                  desc=f"{label}: Close")
        print(f"[model] {label}: saved + closed.")
    except Exception:
        # Leave the workbook open and surface Excel so the failure state is
        # inspectable -- the same triage rule the Node Orchestrator follows.
        try:
            excel.Visible = True
        except com_error:
            pass
        print(f"[model] {label}: FAILED -- workbook left open in Excel for triage.")
        raise


# --------------------------------------------------------------------------
# Pre-flight + post-run validation (openpyxl read-only; never launches Excel)
# --------------------------------------------------------------------------
def preflight():
    """Presence checks + the already-open guard (peek only -- if Excel is not
    running, nothing is launched). Returns a list of failure strings."""
    failures = []
    for label, path in paths.MODEL_CHAIN:
        if os.path.exists(path):
            print(f"[pre  ] OK   model  {label}")
        else:
            failures.append(f"model workbook missing: {label} at {path}")
    for label, path in paths.SOURCE_DEPENDENCIES:
        if os.path.exists(path):
            print(f"[pre  ] OK   source {label}")
        else:
            failures.append(f"source dependency missing: {label} at {path}")
    # ROT-free peek: the September 2026 Office update stopped Excel
    # registering in the Running Object Table, so a GetActiveObject-only check
    # reports "not running" while a close file is open on screen -- exactly the
    # case this guard exists for. attach_running_excel() also looks through the
    # workbook window handles, and never launches anything.
    excel = attach_running_excel()
    if excel is not None:
        open_targets = _open_targets_in(excel)
        for name in open_targets:
            failures.append(f"target already open in Excel: {name} -- close it first")
        if not open_targets:
            print("[pre  ] OK   Excel is running; no chain target is open in it")
    else:
        print("[pre  ] OK   no Excel session with a workbook open (chain will spawn "
              "its own, or hand off to an idle Excel and leave it as found)")
    return failures


def _cached_horizon(path, loc):
    """The Horizon GL_LMC cell's cached value, read without Excel. `loc` is this
    workbook's (sheet, cell) pair from paths.HORIZON_LOC."""
    sheet, cell = loc
    wb = load_workbook(path, read_only=True, data_only=True)
    try:
        return wb[sheet][cell].value
    finally:
        wb.close()


def validate_models(chain_start, pre_model_c7):
    """Post-run proof, per file: required sheets present, saves actually
    persisted to disk (mtime advanced past chain start -- the anti-silent-save
    oracle), Horizon GL_LMC is a real date, and BOTH GL_LMC values are EQUAL
    (a downstream reporting tie, pulled forward to fail fast). Also: the
    model's own GL_LMC never moved BACKWARD across the run."""
    failures = []
    c7s = {}
    for label, path in paths.MODEL_CHAIN:
        try:
            mtime = os.path.getmtime(path)
            if mtime < chain_start - 1:
                failures.append(f"{label}: file mtime predates the run -- the save "
                                f"did not persist to disk (silent-save class)")
            wb = load_workbook(path, read_only=True, data_only=True)
            try:
                present = set(wb.sheetnames)
                for sheet in paths.REQUIRED_SHEETS.get(label, []):
                    if sheet not in present:
                        failures.append(f"{label}: sheet '{sheet}' missing")
                h_sheet, h_cell = paths.HORIZON_LOC[label]
                c7 = wb[h_sheet][h_cell].value
            finally:
                wb.close()
            if not hasattr(c7, "year"):
                failures.append(f"{label}: Horizon {h_cell} is not a "
                                f"date (got {c7!r}) -- refresh/calc did not land")
            else:
                c7s[label] = c7
                print(f"[valid] OK   {label}: GL_LMC = {c7:%Y-%m-%d}")
        except Exception as e:
            failures.append(f"{label}: validation read failed -- {type(e).__name__}: {e}")
    if len(set(c7s.values())) > 1:
        failures.append(f"Horizon GL_LMC DISAGREES across files: "
                        + ", ".join(f"{k}={v:%Y-%m-%d}" for k, v in c7s.items())
                        + " -- the Roll-Up refreshed against a stale model")
    model_c7 = c7s.get("Revenue_Forecast")
    if pre_model_c7 is not None and model_c7 is not None and model_c7 < pre_model_c7:
        failures.append(f"Revenue_Forecast GL_LMC moved BACKWARD "
                        f"({pre_model_c7:%Y-%m-%d} -> {model_c7:%Y-%m-%d}) -- "
                        f"GL_Actuals lost its latest closed month")
    return failures


# --------------------------------------------------------------------------
def main(preflight_only=False):
    print("=" * 70)
    print("  MODEL CHAIN: Revenue_Forecast -> HLV_CIS_Roll-Up")
    print("=" * 70)
    print(f"Visible: {VISIBLE}   inter-file delay: {INTER_FILE_DELAY}s   "
          f"started: {datetime.now().strftime('%Y-%m-%d %H:%M:%S')}")
    print(f"anchor: {paths.ATTACH_ANCHOR}   (shell-launched for full OneDrive auth)")
    print("-" * 70)

    failures = preflight()
    if failures:
        print("\nABORT: pre-flight failed.")
        for f in failures:
            print(f"  - {f}")
        return 11 if any("already open" in f for f in failures) else 10
    if preflight_only:
        print("\nPre-flight PASSED (checks only -- no Excel launched, nothing refreshed).")
        return 0

    chain_start = time.time()
    pre_model_c7 = _cached_horizon(paths.REVENUE_FORECAST,
                                   paths.HORIZON_LOC["Revenue_Forecast"])
    if hasattr(pre_model_c7, "year"):
        print(f"[pre  ] model GL_LMC going in: {pre_model_c7:%Y-%m-%d}")

    try:
        excel, acq = open_excel(visible=VISIBLE, anchor_path=paths.ATTACH_ANCHOR,
                                return_info=True)
    except Exception as e:
        print(f"\nHALT: could not acquire Excel: {type(e).__name__}: {e}")
        traceback.print_exc()
        return 20
    # Spawned-vs-attached is decided by the lib from the pid behind excel.Hwnd
    # (not from a ROT lookup). The lib's blank anchor workbook is not a chain
    # target: close it now so the end-of-chain Workbooks.Count == 0 test is honest.
    we_spawned = acq["owned"]
    close_attach_anchor(excel)
    print(f"[excel] {'spawned' if we_spawned else 'attached to'} Excel pid "
          f"{acq['pid']} via {acq['via']}")

    # Snappier, quieter Excel for headless automation (DisplayAlerts is already off
    # in open_excel). EnableEvents=False is safe here: no event macros run on
    # open in either workbook.
    # Restored in finally only if we attached to a session we did not spawn.
    for _prop, _val in (("ScreenUpdating", False), ("EnableEvents", False)):
        try:
            setattr(excel, _prop, _val)
        except com_error:
            pass

    triage_left_open = False
    try:
        for i, (label, path) in enumerate(paths.MODEL_CHAIN):
            if i > 0:
                print(f"[chain] settling {INTER_FILE_DELAY}s before {label}...")
                time.sleep(INTER_FILE_DELAY)
            t0 = time.time()
            # Whole-file retry: a momentary 'server busy' that outlived the per-call
            # com_retry inside _process_model re-runs the WHOLE file once after a
            # longer settle. A real failure (query error, timeout, read-only) halts.
            for file_try in range(1, FILE_RETRY_ATTEMPTS + 1):
                try:
                    _process_model(excel, label, path)
                    break
                except QueryRefreshError as e:
                    triage_left_open = True
                    print(f"\nHALT: {label} had a Power Query refresh FAILURE: {e}")
                    for q_name, q_msg in e.failures:
                        print(f"  query failed: {q_name}: {q_msg}")
                    print("Earlier files in the chain are saved and valid; later files untouched.")
                    return 24
                except RefreshTimeout as e:
                    triage_left_open = True
                    print(f"\nHALT: refresh timed out on {label}: {e}")
                    print("Earlier files in the chain are saved and valid; later files untouched.")
                    return 22
                except com_error as e:
                    hr = e.args[0] if e.args else None
                    if is_retryable_com_error(e) and file_try < FILE_RETRY_ATTEMPTS:
                        print(f"[chain] {label}: {hresult_name(hr)} survived per-call "
                              f"retries; settling {FILE_RETRY_SETTLE}s, then re-running "
                              f"the whole file (attempt {file_try + 1}/{FILE_RETRY_ATTEMPTS})")
                        _safe_close(excel, os.path.basename(path))
                        time.sleep(FILE_RETRY_SETTLE)
                        continue
                    triage_left_open = True
                    print(f"\nHALT: {label} failed: {type(e).__name__} "
                          f"({hresult_name(hr)}): {e}")
                    traceback.print_exc()
                    print("Earlier files in the chain are saved and valid; later files untouched.")
                    return 20
                except Exception as e:
                    triage_left_open = True
                    print(f"\nHALT: {label} failed: {type(e).__name__}: {e}")
                    traceback.print_exc()
                    print("Earlier files in the chain are saved and valid; later files untouched.")
                    return 20
            print(f"[chain] {label} PASS in {time.time() - t0:.1f}s")
    finally:
        # Leave the user's session exactly as we found it; only quit an Excel we
        # spawned ourselves, and only when it holds no workbooks (never on a
        # triage failure, where the failed workbook is deliberately left open).
        try:
            if we_spawned and not triage_left_open and excel.Workbooks.Count == 0:
                excel.Quit()
            elif not we_spawned:
                excel.DisplayAlerts = True   # restore the user's settings
                excel.ScreenUpdating = True
                excel.EnableEvents = True
        except com_error:
            pass

    print("\n[valid] post-run validation (openpyxl, read-only)...")
    failures = validate_models(chain_start, pre_model_c7)
    if failures:
        print("\nHALT: post-run validation failed.")
        for f in failures:
            print(f"  - {f}")
        print("Workbooks are saved as-is on OneDrive -- inspect before trusting downstream.")
        return 30

    total = time.time() - chain_start
    print()
    print("=" * 70)
    print(f"  MODEL CHAIN COMPLETE in {total:.1f}s -- both workbooks refreshed,")
    print(f"  saved, and Horizon-coherent. OneDrive syncs in the background.")
    print("=" * 70)
    return 0


if __name__ == "__main__":
    sys.exit(main(preflight_only="--preflight" in sys.argv))
