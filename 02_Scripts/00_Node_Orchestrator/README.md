# Node Orchestrator (Cerberus): refresh, global gate, two-phase publish

Python pipeline that refreshes the three **super nodes**, gates them **globally**, and
publishes each to its **PDW** (planning data warehouse) workbook by **fresh-create**.
By design there is no VBA, no staging drive, and one global gate, so the warehouse
never holds a mix of fresh and stale files.

Layout: super nodes in `02_Cerebro\02_Nodes`, the PDW in `02_Cerebro\01_PDW`, the
holiday calendar in `01_PDW\Ancillary`. All roots are set in `paths.py`. Double-click
runners live in `..\..\01_Runners\`.

---

## The three super nodes and their PDW workbooks

| Super node | Gate cell | PDW workbook | Sheets |
|---|---|---|---|
| `DN_NS_AB_REV` | `Controls!D8` | `Revenue.xlsx` | m_rev_fcst, w_rev_fcst, GL Actuals, ARBM, ARBA, MARBA, RBP |
| `DN_HS_PLMD` | `Controls!E22` | `Pipeline.xlsx` | Pipeline_Overview, Qualified_Pipeline, m_backlog_fcst, w_backlog_fcst |
| `DN_HRIS_CoLF` | `Controls!D21` | `CoL.xlsx` | **m_col_fcst**, **w_col_fcst**, COL_ACTUALS, COL_BP, AVG_IC_COS, CARL |

Each gate cell is the node's own `IF(...)` checksum returning 1 or 0, the only 0/1
cell on its `Controls` sheet.

## Files

- `run_cerberus.py`: **top-level orchestrator.** One process: Phase 1 (refresh +
  global gate), then, on a GO, a two-phase-commit publish of all three PDW workbooks
  (stage all, then promote all, or nothing). This is what the runner calls.
- `run_supernode_refresh.py`: **Phase 1.** Refresh all three nodes, verify every query,
  apply the global gate (exposes `run_phase1()`, which `run_cerberus` imports).
- `publish.py`: **Phase 2** passthrough publisher (AB_REV, PLMD): node table to PDW
  sheet, plain values. `stage_and_validate()` + `promote()`.
- `publish_col.py`: **Phase 2** CoLF publisher: the two *derived* sheets
  (`m_col_fcst`, `w_col_fcst`) plus the four passthroughs, fresh-created as `CoL.xlsx`.
- `fast_write.py`: the constant-memory sheet writer both publishers use (xlsxwriter).
- `test_w_col_spread.py`: **regression guard** for the weekly spread and the grain
  validator (frozen fixtures; also runs automatically at publish startup).
- `paths.py`: every path plus the `SUPER_NODES` gate map (a flat module on purpose; see
  its docstring).
- `lib\excel_com.py`: the shared COM engine (also used by the Model Orchestrator).

---

## Phase 1: refresh + GLOBAL gate (`run_supernode_refresh.py`)

Uses the shared `lib\excel_com.py` (`open_excel`, `refresh_all_and_wait`, and so on)
and carries a local `_open_writable()`: the lib's write-verify without its
session-ending `excel.Quit()` branch.

Flow (one Excel session, each node touched once):
1. Pre-flight: every node present, and none already open in Excel (never save over
   someone's eyes-on work).
2. Per node: `_open_writable`, then `refresh_all_and_wait` (raises `QueryRefreshError`
   on any failed query, which catches the silent yellow-triangle failure), then
   `CalculateFullRebuild`, `Save`, read the gate cell, close.
3. **Global gate: run-all, not halt-on-first.** The three nodes are independent, so a
   failure in one must not stop the others saving their own fresh state. Publishing is
   cleared **only if all three refreshed clean AND all three gate cells equal 1.**

**Exit codes:** `0` gate pass, `10`/`11` preflight (node missing / node already open),
`20` COM or unexpected error, `22` refresh timeout, `24` a query failed, `25` a checksum
not equal to 1 or unreadable, or post-run save validation failed.

**Excel acquisition anchor:** `%TEMP%\_excel_attach_anchor.xlsx`. Every Windows machine
has it, it needs no admin rights, and it is regenerated on demand. It is deliberately
never on OneDrive: opening a OneDrive file through the shell reintroduces the
SharePoint/COM authentication problem the anchor exists to avoid.

No node staging: each node is a single refresh-and-save, and a one-touch COM save to a
OneDrive-synced file persists.

---

## Phase 2: the publisher (fresh-create, plain values)

Pattern: **never open the existing PDW target.** Build a brand-new workbook from the
node tables (streamed through `fast_write.py`) and replace the target. Fresh-create
ties to the penny and has no corruption surface; corruption only ever comes from
loading an existing feature-rich workbook and saving it back. The PDW files carry
**no Excel Tables**: sheets are plain value ranges, which is what downstream Power
Query and the monthly reporting read.

**Passthrough** (AB_REV, PLMD, and CoLF's GL sheets): each PDW sheet is one node table
(header + data), written under its PDW name and order, then read back with openpyxl and
validated **cell for cell against the node**, with tolerant equality for three benign
round-trip artifacts:
- float last-digit serialization noise (`isclose`, rel 1e-9 / abs 1e-6),
- an empty string written as an empty cell reads back as `None`,
- a `date` written reads back as a midnight `datetime`.

---

## CoL.xlsx construction (read this before touching the weekly)

CoL.xlsx has four passthrough sheets (same mechanics as above) and **two DERIVED
sheets** built with pandas in `publish_col.py`.

### `m_col_fcst`: monthly unify
`pd.concat(m_fte_fcst, m_ic_fcst)` plus a **`Pop`** flag (`FTE` / `IC`). **Fully
dynamic, no counts hardcoded:** rows flex with hires and terminations, and month
columns are detected by the `<Mon>_<YYYY>` pattern, so the horizon can move freely.
The only fixed thing is the **named dimension contract** (15 dims); a dimension-name
drift **fails loud** rather than mis-shaping the table. Column order: 15 dims, `Pop`,
`Mthly_Base`, `Mthly_Burden` (employee-valued, blank for contractors), then the months.
Ties cell for cell to both sources.

### `w_col_fcst`: weekly spread (the part that must not strand money)

The weekly is a **pure derivation of the monthly**. Its only job is to distribute each
non-zero person-month across its **Sunday-ending weeks** by **working-day weight**
(Mon-Fri minus holidays), self-normalized within a window, so the weekly **sums to the
monthly to the penny by construction** (the weights sum to 1).

**The window differs by population, and this is not a toggle:**

- **Employees (FTE): clip the workday window to `[max(Start, month_start),
  min(Term, month_end)]`.** The employee monthly is already pro-rated by workdays to
  `[Start, Term]` (the query's `Hire_Frac` / `Term_Frac`), so the weekly must land
  dollars only in active weeks.
- **Contractors (IC): use the full calendar month. Never clip to `[Start, Term]`.**
  Contractor cost is placed by **allocation date**; `Start` and `Term` are carried
  through as descriptive fields and never touch it. Some contractors bill before
  their HR start date. Clipping them would give those months an empty (zero-workday)
  window, the weight denominator would be zero, their cost would be stranded and the
  weekly would no longer tie. **Regression trap: never "fix" contractors by clipping
  to Start/Term.**

**Working-day and holiday definition (must match the node's `WORKDAYS` exactly, or it
will not tie):** a day counts if `weekday() < 5` (Mon-Fri) **and** it is not in the
holiday set. The holiday set is `01_PDW\Ancillary\Holiday_Calendar.xlsx`, column
`hol_cal.h_date` only: the same list the node's `WORKDAYS` reads. Weeks that straddle a
month end are split **by day** to the correct month (the `Month` key), and `wk_cost`
is kept **unrounded** for the exact tie.

**Output (long, consistent with `w_rev_fcst` / `w_backlog_fcst`):** 15 dims, `Pop`,
`Month`, `week_end`, `wk_cost`. **The per-person-month tie test is the guardrail:** it
fails loud if the holiday list or a window ever drifts.

### Assembly
`assemble_col_xlsx` fresh-creates CoL.xlsx in the six-sheet order, converting pandas
`NA` to `None` and `Timestamp` to `datetime` on write; `validate_col_xlsx` re-opens it
and confirms sheet order, the derived round-trip and the four passthrough ties.

### Hardening
Both publishers **validate, then promote**: they stage to a `_staging_<pid>_` sibling,
validate it, then `os.replace` it atomically onto the live PDW file, so the live file
is never touched before the tie passes. CoLF adds: **dimension drift is a hard halt**
(a dropped source dimension would otherwise ship as a silent all-blank column); text
dates are coerced, and an unparseable date halts loudly; text beginning with `=` is
forced to a string so it can never be stored as a formula.

**The weekly spread's blind spot.** `wk_cost = val * cnt / total` self-normalizes, so
the sum-tie is *structurally blind* to a wrong per-week **placement**: clipping a
contractor, dropping the employee clamp, or a week-end, holiday or leap-day bug all
keep the monthly sum green. `test_w_col_spread.py` is the guard: 8 frozen placement
fixtures (expected rows hand-derived from a raw calendar, **not** generated by the code
under test), a validator positive / negative / blank-key sub-test, and an `.xlsx`
round-trip of the row conversion (written with openpyxl, not the publisher's xlsxwriter
path). It is **mutation-tested**: clipping contractors fails two fixtures, and
dropping the employee clamp fails three. Its placement and validator checks run at publish **startup** (in memory, no
I/O, no real data), so a code regression aborts the publish.

---

## How to run

Close any open PDW workbook in Excel first.

- **`01_Runners\run_cerberus.cmd`** (double-click): the full pipeline. Refresh all three
  nodes, apply the global gate, then on a GO stage and validate all three PDW workbooks
  and promote them atomically. If the gate holds or any stage fails, nothing is
  published.
- **`py run_cerberus.py --no-publish`**: refresh and gate only; never publishes.
- **`py run_cerberus.py --publish-only`**: skip Phase 1 (no refresh, no Excel, no live
  gate) and publish the nodes as they sit on disk. The two-phase commit, the round-trip
  validation and the self-test still run. Use it only when the nodes are already
  freshly refreshed and gate-clean.
- **`py run_supernode_refresh.py --preflight`**: checks node presence; launches nothing.
- **`py test_w_col_spread.py`**: the fixture guard on its own (needs pandas, openpyxl
  and xlsxwriter; no Excel and no data).

**Exit codes (`run_cerberus`):** `0` published, `10` Phase-1 preflight, `20` Phase-1
refresh error, `30` GATE HELD, `40` publish refused (self-test failed, destination
locked, or a stage failed), `50` PARTIAL PROMOTE (reconcile). Every non-zero code leaves
the three PDW files **unchanged**, except `50`.
