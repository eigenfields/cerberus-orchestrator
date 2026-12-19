"""
Excel COM helpers shared by the Node and Model Orchestrators.

Live callers use the acquisition, refresh and retry helpers: open_excel
(shell-launch + window-handle attach), attach_running_excel,
close_attach_anchor, refresh_all_and_wait, is_workbook_open, com_retry and the
HRESULT helpers. Each orchestrator opens workbooks with its own local
_open_writable and recalculates with CalculateFullRebuild.

open_workbook (read-write or fail loudly) and calculate are kept but are not
used by the current orchestrators. run_macro, assert_clean_quit,
force_quit_excel and show_workbook_for_triage
served the earlier VBA node chains, where each node's macro saved and quit
Excel itself and a surviving Excel meant failure. The current orchestrators
run no VBA; those helpers are kept for that pattern. Comments that mention
Save_State / Node_Save_State refer to that legacy save-and-quit macro, which is
not part of this repository.
"""

import csv
import io
import os
import subprocess
import tempfile
import time
import pythoncom
import win32com.client
import win32con
import win32gui
import win32process
from pywintypes import com_error

XL_CALC_MANUAL = -4135
XL_CALC_AUTO = -4105
XL_READ_WRITE = 2  # xlReadWrite for Workbook.ChangeFileAccess

# Window-handle attach (see open_excel). WM_GETOBJECT with OBJID_NATIVEOM asks an
# Excel workbook window (class EXCEL7) for its native object model: the Window
# object, whose .Application is the live Excel.Application. This is the same
# technique xlwings uses; it does not depend on the Running Object Table.
WM_GETOBJECT = 0x003D
OBJID_NATIVEOM = -16
ATTACH_ANCHOR_NAME = "_excel_attach_anchor.xlsx"


# --------------------------------------------------------------------------
# COM "server busy" retry  (RPC_E_CALL_REJECTED and friends)
# --------------------------------------------------------------------------
# Excel is a single-threaded-apartment COM server: a call that arrives while it
# is still finalizing the previous operation (closing/saving a prior workbook, a
# transient internal modal) is REJECTED with a momentary HRESULT. The call did
# not fail -- Excel just was not ready for that instant. The remedy is to wait a
# beat and re-issue. com_retry() does that LOUDLY: every retry is logged with the
# HRESULT name, so a persistent fault names itself instead of hiding.
RPC_E_CALL_REJECTED         = -2147418111  # 0x80010001 "Call was rejected by callee."
RPC_E_SERVERCALL_RETRYLATER = -2147417846  # 0x8001010A
RPC_E_SERVERCALL_REJECTED   = -2147418110  # 0x80010002

_RETRYABLE_HRESULTS = {
    RPC_E_CALL_REJECTED:         "RPC_E_CALL_REJECTED",
    RPC_E_SERVERCALL_RETRYLATER: "RPC_E_SERVERCALL_RETRYLATER",
    RPC_E_SERVERCALL_REJECTED:   "RPC_E_SERVERCALL_REJECTED",
}


def hresult_name(hr):
    """Readable name for an HRESULT we retry on; else its 0x hex."""
    if hr in _RETRYABLE_HRESULTS:
        return _RETRYABLE_HRESULTS[hr]
    try:
        return f"0x{hr & 0xFFFFFFFF:08X}"
    except TypeError:
        return repr(hr)


def is_retryable_com_error(exc):
    """True iff exc is a com_error whose HRESULT is a momentary 'server busy'."""
    return (isinstance(exc, com_error) and bool(exc.args)
            and exc.args[0] in _RETRYABLE_HRESULTS)


def com_retry(thunk, desc="COM call", attempts=6, delay=2.0, log=print):
    """Invoke zero-arg `thunk`, retrying ONLY on a momentary 'server busy'
    HRESULT (RPC_E_CALL_REJECTED and friends). Any other com_error, or any
    non-COM exception, propagates immediately -- we never mask a real failure.
    Every retry is logged. Re-raises the last busy-error if attempts run out."""
    last = None
    for attempt in range(1, attempts + 1):
        try:
            return thunk()
        except com_error as e:
            if not is_retryable_com_error(e):
                raise
            last = e
            hr = e.args[0]
            if attempt < attempts:
                log(f"[retry] {desc}: Excel busy ({hresult_name(hr)}), "
                    f"attempt {attempt}/{attempts}; waiting {delay:.1f}s")
                time.sleep(delay)
            else:
                log(f"[retry] {desc}: Excel STILL busy ({hresult_name(hr)}) after "
                    f"{attempts} attempts {delay:.1f}s apart -- giving up")
    raise last


class FaultTestFailure(Exception):
    """Raised when a node's Python-side fault gate fails before publish."""


class PublishFailure(Exception):
    """Raised when the publish macro errored or didn't auto-quit Excel."""


class RefreshTimeout(Exception):
    """Raised when query refresh doesn't complete within the timeout window."""


class QueryRefreshError(Exception):
    """
    Raised when one or more Power Query connections finished refreshing in an
    ERROR state -- the yellow-triangle "failed to load" case in the Data >
    Queries & Connections pane.

    Carries .failures: a list of (query_name, error_text) so the chain can
    name exactly which queries failed. The node protocol leaves the workbook
    open and visible for triage when this is raised.
    """

    def __init__(self, failures):
        self.failures = list(failures)  # list[tuple[str, str]]
        names = ", ".join(n for n, _ in self.failures) or "(unknown)"
        super().__init__(
            f"{len(self.failures)} Power Query connection(s) failed to refresh: {names}"
        )


def _excel_pids():
    """Set of live EXCEL.EXE process ids (tasklist; no extra dependency)."""
    out = subprocess.run(
        'tasklist /FI "IMAGENAME eq EXCEL.EXE" /FO CSV /NH',
        capture_output=True, text=True,
    ).stdout
    return {
        int(row[1]) for row in csv.reader(io.StringIO(out))
        if len(row) > 1 and row[0].upper() == "EXCEL.EXE"
    }


def excel_pids():
    """Public view of the live EXCEL.EXE process ids (see _excel_pids)."""
    return _excel_pids()


def wait_for_spawned_excel_to_exit(baseline_pids, timeout=120, settle=2.0, poll=0.5):
    """
    Block until every EXCEL.EXE that was NOT already running when the
    orchestrator started -- i.e. not in baseline_pids -- has fully exited,
    then pause a short `settle`. Returns (waited_seconds, timed_out).

    On the 2026 M365 builds Excel can take anywhere from ~2s to ~60s to
    actually terminate after a VBA Application.Quit, and acquiring the next
    node's Excel while the previous instance is still tearing down races: the
    next workbook can be left open after its publish. Waiting for the real
    exit makes the hand-off deterministic regardless of teardown speed, and is
    usually FASTER than a fixed sleep when teardown is quick.

    baseline_pids is the set of EXCEL.EXE pids present before the orchestrator
    spawned anything (a user's own open Excel). Those are never waited on, so
    this is a no-op in attended runs where the orchestrator attaches to the
    user's Excel instead of spawning. In an unattended Run All baseline is
    typically empty, so this waits for Excel to be fully gone.
    """
    baseline = set(baseline_pids or ())
    start = time.time()
    while time.time() - start < timeout:
        if not (_excel_pids() - baseline):
            time.sleep(settle)
            return time.time() - start, False
        time.sleep(poll)
    return time.time() - start, True


def _excel7_windows():
    """(hwnd, pid) for every EXCEL7 workbook window under every XLMAIN window."""
    mains = []

    def _top(h, _):
        if win32gui.GetClassName(h) == "XLMAIN":
            mains.append(h)

    win32gui.EnumWindows(_top, None)
    found = []
    for m in mains:
        _, pid = win32process.GetWindowThreadProcessId(m)

        def _child(h, _):
            if win32gui.GetClassName(h) == "EXCEL7":
                found.append((h, pid))

        try:
            win32gui.EnumChildWindows(m, _child, None)
        except Exception:
            pass  # window vanished mid-enumeration
    return found


def _application_from_excel7(hwnd):
    """Excel.Application behind a workbook window handle, bypassing the ROT."""
    lres = win32gui.SendMessageTimeout(
        hwnd, WM_GETOBJECT, 0, OBJID_NATIVEOM, win32con.SMTO_ABORTIFHUNG, 2000
    )[1]
    if not lres:
        return None
    disp = pythoncom.ObjectFromLresult(lres, pythoncom.IID_IDispatch, 0)
    return win32com.client.Dispatch(disp).Application


def _ensure_anchor(path):
    """Create the blank anchor workbook if it is missing. Safe to delete anytime."""
    if not os.path.exists(path):
        from openpyxl import Workbook
        wb = Workbook()
        wb.active["A1"] = (
            "Cerberus Node Orchestrator attach anchor. Safe to delete; "
            "recreated on demand by lib/excel_com.py."
        )
        wb.save(path)


def _has_workbook(excel, name):
    for wb in excel.Workbooks:
        if wb.Name.lower() == name.lower():
            return True
    return False


def close_attach_anchor(excel):
    """Close the anchor workbook (never saved) once the real workbook is open."""
    try:
        for wb in list(excel.Workbooks):
            if wb.Name.lower() == ATTACH_ANCHOR_NAME.lower():
                wb.Close(SaveChanges=False)
    except com_error:
        pass


def attach_running_excel():
    """
    Attach to an ALREADY-RUNNING Excel without launching one; None if there is
    nothing attachable. Running Object Table fast path first, then any
    workbook window (EXCEL7) via WM_GETOBJECT. An Excel sitting at its Start
    screen has no workbook window and returns None, which is the right answer
    for callers asking "what does the user have open" (nothing).
    Never restyles, never quits, never launches.
    """
    pythoncom.CoInitialize()
    try:
        return win32com.client.GetActiveObject("Excel.Application")
    except com_error:
        pass
    for h7, _pid in _excel7_windows():
        try:
            app = _application_from_excel7(h7)
            if app is not None:
                return app
        except com_error:
            continue
    return None


def open_excel(visible: bool = False, launch_timeout: int = 60, anchor_path: str = None,
               return_info: bool = False):
    """
    Get an Excel instance with full Office sign-in / SharePoint write auth.

    return_info=True returns (excel, info) where info = {"owned": bool,
    "via": "rot" | "anchor", "pid": int}. "owned" is True only when this call
    started the Excel process; attach-aware callers (the Model Orchestrator)
    use it to decide whether Quit at the end is theirs to call.

    Acquisition, in order:

    1. Running Object Table fast path: GetActiveObject("Excel.Application").
       If Excel is registered there, attach to it (this still works whenever
       Excel happens to register).

    2. Shell-launch + window-handle attach. Open a blank ANCHOR workbook via
       the shell (os.startfile, i.e. a double-click). That goes through
       Office's normal interactive startup path, so the resulting Excel gets
       the full Office sign-in. If Excel is already running, the shell hands
       the anchor to that instance instead (no new process). Then attach by
       asking the anchor's workbook window (class EXCEL7) for its native
       object model (WM_GETOBJECT / OBJID_NATIVEOM) and take .Application.
       Callers drop the anchor with close_attach_anchor() once it has done
       its job (open_workbook() does this itself).

    Why path 2 exists: the September 2026 Office update (observed on
    Microsoft 365 Apps build 16.0.20430.20048, applied 2026-09-17; the same
    month's KB5002914 broke Excel COM automation on Office 2021/2024 LTSC)
    stopped a shell-launched Excel from reliably registering itself in the
    Running Object Table. GetActiveObject then fails with MK_E_UNAVAILABLE
    (0x800401E3) for 60s+, even with a workbook open, even after focus
    changes. Measured 2026-09-22: 7 of 8 launches never registered. The
    window-handle attach needs no ROT entry and attached in 0.6-5.6s in
    every test, including hand-off into an already-running Excel and a
    launch while the previous instance was still tearing down after Quit.

    Why NOT DispatchEx: a process spawned through COM activation skips
    Office's interactive sign-in. It half-authenticates to SharePoint --
    opens succeed, writes silently fail to persist. Empirically verified.
    Path 2 keeps the shell launch for exactly this reason; only the ATTACH
    is different.

    Ownership: we own the instance only if the pid behind excel.Hwnd did not
    exist before the launch. (Do not infer from "a new pid appeared": a shell
    hand-off spawns a short-lived helper EXCEL.EXE even when the anchor lands
    in the user's existing instance.) Visible is applied only to an instance
    we own; a user-launched Excel is never hidden.

    Caller MUST NOT call excel.Quit() if we attached to a user-launched
    Excel -- it would kill any other workbooks they have open. The VBA's
    Save_State sub correctly handles both cases:
      - Workbooks.Count == 1 (we spawned Excel for ourselves) -> Application.Quit
      - Workbooks.Count > 1 (user has other work open) -> just close the master
    """
    pythoncom.CoInitialize()

    excel = None
    excel_was_running = False
    try:
        excel = win32com.client.GetActiveObject("Excel.Application")
        excel_was_running = True
        rot_status = "registered"
        via = "rot"
    except com_error as e:
        rot_status = f"not registered ({hex(e.hresult & 0xFFFFFFFF)})"

    if excel is None:
        if anchor_path is None:
            anchor_path = os.path.join(tempfile.gettempdir(), ATTACH_ANCHOR_NAME)
        anchor_path = os.path.normpath(anchor_path)
        _ensure_anchor(anchor_path)

        before = _excel_pids()
        os.startfile(anchor_path)
        t_launch = time.time()
        deadline = t_launch + launch_timeout
        last_err = None
        relaunches = 0
        while time.time() < deadline:
            for h7, _pid in _excel7_windows():
                try:
                    app = _application_from_excel7(h7)
                    if app is not None and _has_workbook(app, ATTACH_ANCHOR_NAME):
                        excel = app
                        break
                except com_error as e:
                    last_err = e  # Excel still initialising; retry
            if excel is not None:
                break
            # A hand-off to an instance that is mid-teardown after Quit can be
            # swallowed. Re-issue the open every 20s; harmless if the first
            # one landed (it just activates the already-open anchor).
            if time.time() - t_launch > 20 * (relaunches + 1):
                os.startfile(anchor_path)
                relaunches += 1
            time.sleep(0.3)
        else:
            raise RuntimeError(
                f"Could not attach to Excel within {launch_timeout}s after opening "
                f"the anchor workbook {anchor_path}. ROT: {rot_status}; EXCEL.EXE "
                f"pids: {sorted(_excel_pids())}; EXCEL7 windows: "
                f"{len(_excel7_windows())}; last COM error: {last_err}. Check that "
                f".xlsx files open in Excel, and Task Manager for a hung EXCEL.EXE."
            )

        _, owner_pid = win32process.GetWindowThreadProcessId(excel.Hwnd)
        excel_was_running = owner_pid in before
        via = "anchor"

    # Only force Visible if we own the instance -- never override the
    # visibility state of a user-launched Excel session.
    if not excel_was_running:
        excel.Visible = visible

    excel.DisplayAlerts = False
    if return_info:
        _, pid = win32process.GetWindowThreadProcessId(excel.Hwnd)
        return excel, {"owned": not excel_was_running, "via": via, "pid": pid}
    return excel

def open_workbook(excel, path: str):
    """
    Open a workbook with an explicit write-mode request and verify it.

    Why this is non-trivial: when a half-authenticated Excel opens a
    OneDrive-synced file, OneDrive's coauthoring layer may downgrade the open
    to read-only (a COM-activated process can't authenticate to OneDrive's
    coauthoring service the way the user's main Excel session can). The
    default Workbooks.Open call accepts that downgrade silently, and any
    subsequent Save() operations look like they succeed but never persist.

    Defense in depth:
    1. Pass ReadOnly:=False explicitly so we ask for write mode at open
    2. If the workbook still comes back read-only, attempt ChangeFileAccess
       to upgrade
    3. If even that fails, raise PublishFailure with a clear message;
       fake-pass is never acceptable
    """
    wb = excel.Workbooks.Open(
        path,
        ReadOnly=False,
        IgnoreReadOnlyRecommended=True,
    )

    if wb.ReadOnly:
        # OneDrive (or another lock holder) downgraded us. Try to upgrade.
        try:
            wb.ChangeFileAccess(Mode=XL_READ_WRITE, Notify=False)
        except com_error:
            pass  # ChangeFileAccess itself can throw; we re-check ReadOnly below

    if wb.ReadOnly:
        # Upgrade failed. Bail loud rather than fake-passing.
        wb_name = wb.Name
        try:
            wb.Close(SaveChanges=False)
        except com_error:
            pass
        # Never call excel.Quit() on a session that still
        # holds the user's other workbooks -- it would close their work, and
        # (when chains share one Excel) clobber a prior node's left-open
        # triage state. Drop our own attach anchor first, then quit ONLY if
        # nothing else remains open, i.e. this is an instance we spawned just
        # for ourselves.
        close_attach_anchor(excel)
        try:
            if excel.Workbooks.Count == 0:
                excel.Quit()
        except com_error:
            pass
        raise PublishFailure(
            f"Workbook '{wb_name}' opened READ-ONLY despite explicit write request, "
            f"and ChangeFileAccess upgrade failed. Likely cause: OneDrive coauthoring "
            f"lock from a pending sync, or an orphaned EXCEL.EXE from a prior run "
            f"holding the file. Check Task Manager for stray Excel processes and "
            f"OneDrive sync status before retrying."
        )

    # The real workbook is open in write mode: the attach anchor (if open_excel
    # used one) has done its job. Close it so Save_State's Workbooks.Count
    # decision sees only the node workbook (or the user's own work).
    close_attach_anchor(excel)

    return wb


def run_macro(excel, wb, sub_name: str, module: str = "Module1"):
    """
    Invoke a VBA sub by name. Defaults to 'Module1', the single-module
    convention every node workbook follows.

    Run signature: 'WorkbookName.xlsm'!Module1.SubName
    """
    macro_path = f"'{wb.Name}'!{module}.{sub_name}"
    excel.Run(macro_path)


def _com_error_text(e):
    """Best-effort human-readable text out of a pywintypes com_error."""
    try:
        info = getattr(e, "excepinfo", None)
        if info and len(info) > 2 and info[2]:
            return str(info[2]).strip()
    except Exception:
        pass
    try:
        txt = getattr(e, "strerror", None)
        if txt:
            return str(txt).strip()
    except Exception:
        pass
    return str(e)


def refresh_all_and_wait(wb, timeout_seconds: int = 600, poll_interval: float = 0.5):
    """
    Refresh every Power Query connection SYNCHRONOUSLY and verify each one
    actually succeeded. Raises QueryRefreshError naming any connection that
    finished in an error state.

    Why NOT wb.RefreshAll(): RefreshAll is a fire-and-forget batch. A query
    that fails to load (the yellow-triangle "failed to load" case) stops
    refreshing exactly like a successful one, and RefreshAll never raises or
    otherwise reports the error. The checksum fault gate downstream then reads
    whatever is on the sheet -- which after a failed refresh is STALE data
    that can still checksum to 1 -- so a silent query failure would sail all
    the way to the publish step. (Polling for Refreshing == False only proves
    "refresh stopped", not "refresh succeeded".)

    The fix: force BackgroundQuery = False on each connection and call
    conn.Refresh() one at a time. A *synchronous* Power Query refresh raises a
    com_error when its query errors, which we trap per connection and collect.
    Every connection is attempted (one bad query never hides the others), then
    we raise once with the full list.

    Dependency ordering is safe: Power Query re-evaluates each query's upstream
    dependencies on demand, so per-connection order only affects whether an
    upstream query is evaluated more than once (seconds of cost), never
    correctness. Connections flagged out of RefreshAll
    (RefreshWithRefreshAll = False) are skipped to preserve the workbook's
    intent, exactly as RefreshAll would.

    timeout_seconds applies to the belt-and-suspenders completion poll that
    follows (nothing should still be refreshing once the synchronous calls
    return, but we poll so a stray async connection can't slip through);
    RefreshTimeout is raised if exceeded.
    """
    failures = []

    for conn in list(wb.Connections):
        try:
            name = conn.Name
        except com_error:
            continue  # connection vanished mid-enumeration; nothing to do

        # Preserve RefreshAll's selection: skip anything flagged out of it.
        try:
            if conn.RefreshWithRefreshAll is False:
                continue
        except (com_error, AttributeError):
            pass

        # Force synchronous evaluation so a failed query RAISES here instead
        # of finishing quietly in an error state.
        try:
            conn.OLEDBConnection.BackgroundQuery = False
        except (com_error, AttributeError):
            pass

        try:
            conn.Refresh()
        except com_error as e:
            failures.append((name, _com_error_text(e)))

    # Belt-and-suspenders: with BackgroundQuery forced off nothing should
    # still be refreshing, but poll so a stray async connection can't slip
    # through before we hand control back for the fault gate / publish.
    start = time.time()
    while time.time() - start < timeout_seconds:
        still_refreshing = False
        for conn in wb.Connections:
            try:
                if conn.OLEDBConnection.Refreshing:
                    still_refreshing = True
                    break
            except (com_error, AttributeError):
                # Some connection types don't expose .Refreshing; skip them.
                pass
        if not still_refreshing:
            break
        time.sleep(poll_interval)
    else:
        raise RefreshTimeout(
            f"Refresh did not complete within {timeout_seconds}s. "
            f"At least one connection still reports Refreshing=True."
        )

    if failures:
        raise QueryRefreshError(failures)


def calculate(excel):
    """Force a full workbook recalc. Use after refresh_all_and_wait()."""
    excel.Calculate()


def is_workbook_open(excel, wb_name: str) -> bool:
    """
    Check whether a specific workbook is still open in Excel.

    The success signal after publish is that OUR workbook is closed
    (Node_Save_State ran). We don't care whether Excel itself is fully
    dead: Application.Quit is asynchronous, so Excel can still respond
    to COM calls for a moment while it tears down. The reliable signal
    is whether our workbook by name is in the Workbooks collection.
    """
    try:
        for wb in excel.Workbooks:
            if wb.Name == wb_name:
                return True
        return False
    except (com_error, AttributeError):
        # Excel itself has fully terminated -- our workbook is definitely closed
        return False


def assert_clean_quit(
    excel,
    wb_name: str,
    node_name: str,
    status_sheet: str = None,
    status_cell: str = None,
    timeout: float = 30.0,
    poll_interval: float = 0.5,
):
    """
    After running the publish macro, verify our workbook closed.

    Two paths:
    - Workbook closed (success): Excel may still be alive if Save_State went
      the Else branch (Workbooks.Count > 1 at decision time, e.g., a second
      workbook was still open). Force Quit to prevent orphan EXCEL.EXE
      processes from lingering and holding OneDrive locks across runs.
    - Workbook still open (failure): publish failed mid-flow. Make Excel
      visible so the user can triage. Do NOT quit; the user wants to see
      the failure state. If status_sheet/status_cell were provided, read the
      VBA error text the macro wrote there and include it in the exception
      message.
    """
    # Save_State's close (Application.Quit when Count==1, else ThisWorkbook.Close)
    # is ASYNCHRONOUS. After the publish macro returns, the
    # workbook can still be in the collection for a fraction of a second -- and
    # in some hosts the lag is longer than in a console process. Poll the
    # tombstone for a short window
    # instead of checking once; only a workbook that is STILL open after
    # `timeout` is a genuine publish failure.
    deadline = time.time() + timeout
    while is_workbook_open(excel, wb_name):
        if time.time() >= deadline:
            break
        try:
            pythoncom.PumpWaitingMessages()  # let the STA complete the async close
        except Exception:
            pass
        time.sleep(poll_interval)
    else:
        # Workbook left the collection -> Save_State closed it cleanly. Success.
        # Do NOT call excel.Quit(): if we're attached to the user's Excel it
        # would close all their other workbooks.
        return

    # Fell out of the loop via break: still open after the timeout -> a real
    # publish failure. Read the VBA status cell (if provided), surface the
    # workbook for triage, and raise.
    vba_error = ""
    if status_sheet and status_cell:
        try:
            for wb in excel.Workbooks:
                if wb.Name == wb_name:
                    cell_value = wb.Worksheets(status_sheet).Range(status_cell).Value
                    if cell_value:
                        vba_error = str(cell_value)
                    break
        except (com_error, AttributeError):
            pass

    try:
        excel.Visible = True
    except com_error:
        pass

    msg = (
        f"{node_name}: Workbook '{wb_name}' still open {timeout:.0f}s after publish. "
        f"Workbook left open for triage."
    )
    if vba_error:
        msg += f"\n  VBA reported: {vba_error}"
    raise PublishFailure(msg)


def force_quit_excel(excel):
    """
    No-op under Dispatch mode. We are attached to the user's main Excel
    session, so calling Quit would close their other open workbooks. If a
    protocol fails mid-flight, the master workbook is left open in the user's
    Excel for triage; the user can close it manually after inspecting.

    Kept as a function so callers need no special case.
    """
    pass


def show_workbook_for_triage(excel, wb, sheet_name: str = None):
    """
    On a Python-side fault-gate failure, surface the workbook so that when the
    user comes back they find it open with the diagnostic sheet active.
    """
    excel.Visible = True
    if sheet_name:
        wb.Worksheets(sheet_name).Activate()
