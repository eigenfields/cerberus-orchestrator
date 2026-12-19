# Model Orchestrator

Refreshes the two model workbooks in dependency order: open, RefreshAll (waited),
calculate, save, close, one file at a time. The monthly close then never needs a
hand-typed date or a manual refresh ritual. It is the sibling of
`00_Node_Orchestrator`: the nodes refresh the PDW, and this refreshes the models that
read it.

**This automates the refresh mechanics only.** The `HLV_CIS_Roll-Up` stays a manual,
eyes-on close file. The reconciliation judgment stays human; the clicking does not.

## The chain, in order (order is load-bearing)

| # | Workbook | Why this position |
|---|----------|-------------------|
| 1 | `01_Models\01_Reports\01_Forecasting\Revenue_Forecast.xlsm` | Derives the last closed GL month (GL_LMC) at `I&D!C7` as `=MAX(GL_Actuals[Period])` inside the **Horizon** table. Must be refreshed, calculated and **saved first**, because the Roll-Up reads it from disk. |
| 2 | `03_Financials\HLV_CIS_Roll-Up.xlsx` | Its `Horizon` query reads the model's Horizon table (GL_LMC lands at `Params!C6`). `GL_Data` holds both GL feeds side by side: `HLV_CIS` reads `03_Source\DN_NS_CIS\HLV\HLV_CIS.csv`, and `HLV_CIS_BP` reads `03_Source\DN_NS_CIS\PRACTICE\HLV_CIS_BP.csv`. |

A 20-second settle delay runs between the two files, so Office/OneDrive authentication
and co-authoring state can settle.

## Idempotency and where the data comes from

Every Power Query in both workbooks reads **local files only**: the NetSuite
saved-search CSV exports under `02_Cerebro\03_Source\DN_NS_CIS\`, the PDW workbooks,
and the model itself. No live NetSuite, no web calls, no credentials. **Re-running the
chain without new source files reproduces the same numbers.** That is also why there is
no staging or rollback: a failed run leaves earlier files saved and valid, the failed
file open for triage, and later files untouched.

The CSVs are manual NetSuite exports whose saved searches return **closed periods
only**, so `=MAX(GL_Actuals[Period])` can never roll onto a half-closed month. Fresh
CSVs and a fresh PDW are the data-hygiene step *before* this chain (run the Node
Orchestrator first when the PDW needs refreshing).

## Safety design (load-bearing decisions)

1. **No staging.** Staging only matters for repeated macro publishes into one
   OneDrive workbook. This chain touches each workbook exactly once through a fully
   authenticated Excel, so there is nothing to stage.
2. **Excel is acquired by shell launch plus window-handle attach, never `DispatchEx`**,
   imported from `00_Node_Orchestrator/lib/excel_com.py` (one shared module, no drifting
   copies). The September 2026 Office update stopped a shell-launched Excel from
   registering in the Running Object Table, so the lib attaches through the workbook
   window handle instead (see `open_excel`'s docstring). This chain closes the lib's
   blank anchor workbook right after acquisition, and whether Excel was spawned or
   attached comes from the lib's `return_info`, not from a Running Object Table lookup.
3. **A local `_open_writable()` instead of the lib's `open_workbook()`.** The lib's
   read-only failure path calls `excel.Quit()`, which is correct for a fresh instance
   but would end the user's session in attach mode. The local version does the same
   write-mode check and never quits anything.
4. **The already-open guard.** If any target workbook is open in Excel, the chain
   aborts **by name before touching anything**. Saving over a half-edited interactive
   session of an eyes-on close file is the worst failure mode, so it is made impossible,
   not just unlikely. The check does not rely on the Running Object Table
   (`attach_running_excel`), because a `GetActiveObject`-only check can report "not
   running" while a close file is open.
5. **Attach-aware teardown.** An Excel the chain spawned is quit when empty; an Excel
   it attached to is left exactly as found (alerts restored, nothing closed, never
   quit).
6. **Post-run validation (openpyxl, read-only).** Required sheets are present; each
   file's modified time advanced past the chain start (**the anti-silent-save check**: a
   save that did not persist fails here, by name); GL_LMC is a real date and is
   **identical across both files**; and the model's GL_LMC never moved backward.

## Usage

```
py run_model_chain.py               # full chain
py run_model_chain.py --preflight   # checks only; never launches Excel
```

or double-click `01_Runners\run_model_orchestrator.cmd`.

A chain-spawned Excel runs **visibly**: `Visible=False` does not stick on a
shell-launched Excel, so you can watch each workbook open, refresh and close, and the
instance quits itself when the chain ends. That is accepted deliberately, because the
shell launch is what makes authentication work.

## Exit codes and triage

| Code | Meaning | Triage |
|------|---------|--------|
| 0  | Chain and validation passed | Nothing to do; OneDrive syncs in the background. |
| 10 | Pre-flight: a model workbook or source file is missing | Fix the path or re-pull the export; paths live in `paths.py`. |
| 11 | Pre-flight: a target workbook is already open in Excel | Close it and re-run. |
| 20 | COM or refresh failure mid-chain | The failed workbook is left open and visible; earlier files are saved and valid, later files untouched. Fix, close it, re-run (idempotent). |
| 22 | RefreshAll did not complete within the timeout | Same triage as 20; check the source file the query reads. |
| 24 | A Power Query refresh failed | The failing query names are printed. Same triage as 20. |
| 30 | Post-run validation failed | Read the named failure. A GL_LMC mismatch means the Roll-Up refreshed against a stale model; re-run the chain. Files are saved as-is; do not trust downstream until it passes. |

## Repointing

All paths live in `paths.py`, one file to repoint. It is deliberately flat (not a
`config/` package): both orchestrator directories share `sys.path` at runtime, and a
second package would collide. The COM layer is imported from
`00_Node_Orchestrator/lib/excel_com.py`; if that package moves, update `NODE_ORCH_DIR`
in `run_model_chain.py`.

Downstream reporting reads the Roll-Up. This chain replaces the manual refresh
ritual, not the downstream validation.
