# Cerberus: a gated refresh-and-publish orchestrator for an Excel planning stack

A finance team's forecast lived in three Excel workbooks ("super nodes"): revenue,
pipeline and cost of labor. Each is a Power Query ETL over ERP, CRM and HRIS exports.
Downstream models and the monthly reporting read a small planning data warehouse (PDW)
of plain-value workbooks that the nodes publish to.

Cerberus is the Python process that runs that layer end to end from one double-click:
refresh every node, check every node's own checksum, and publish all three warehouse
workbooks together or not at all.

- **One global gate, not three local ones.** A node failing its checksum holds the
  publish for **all** nodes, so the warehouse never holds a mix of fresh and stale
  files. The other nodes still refresh and save their own state; they just do not
  publish.
- **Publishing is a two-phase commit.** Every target is built fresh into a staging
  sibling, read back and tied cell for cell to the node table it came from, and only
  then promoted with an atomic `os.replace`. A failure before promotion leaves every
  live file untouched.
- **The one derived table has a regression guard that is mutation-tested.** The
  weekly cost-of-labor spread sums to the monthly by construction, so a sum check
  cannot see a wrong week. A frozen-fixture suite can, and deliberately breaking the
  two known traps makes it fail.
- **The node logic is in here too.** All three nodes' Power Query (M) code ships,
  each with a reference README covering the data flow, every query, and the rules
  fixed during the build.

> **About this repository.** The company name (Halvern), practice names and paths are
> placeholders, and no data ships. The code is the production code, sanitized:
> identifiers are replaced, the root folder is `C:\FPA`, and tenant ids in the VBA are
> `<placeholders>`. The sample run log is a real run with its row counts replaced by
> `n` and the anchor path shown as `%TEMP%`; column counts, timings, gates and exit
> codes are as logged. Some printed labels still say "openpyxl" for the publish step,
> which writes with xlsxwriter.

---

## What is in here

| Path | What it is |
|---|---|
| `01_Runners\run_cerberus.cmd` | Double-click runner: the full refresh, gate and publish |
| `01_Runners\run_model_orchestrator.cmd` | Double-click runner: refresh the two downstream models in order |
| `02_Scripts\00_Node_Orchestrator\` | Cerberus itself: Phase 1, Phase 2, the publishers, the COM engine, the tests. [README](02_Scripts/00_Node_Orchestrator/README.md) |
| `02_Scripts\01_Model_Orchestrator\` | The downstream model chain (revenue forecast, then the statement roll-up). [README](02_Scripts/01_Model_Orchestrator/README.md) |
| `03_Power_Query\DN_NS_AB_REV\` | Revenue node: T&M and allocation-based forecast, GL revenue baselines. [README](03_Power_Query/DN_NS_AB_REV/README.md) |
| `03_Power_Query\DN_HS_PLMD\` | Pipeline node: CRM pipeline, close rates, backlog forecast. [README](03_Power_Query/DN_HS_PLMD/README.md) |
| `03_Power_Query\DN_HRIS_CoLF\` | Cost-of-labor node: employee and contractor forecast, GL labor baselines. [README](03_Power_Query/DN_HRIS_CoLF/README.md) |
| `00_Hydra\Hydra_v2.bas` | VBA module: one button per node that opens the source reports to export before a run |
| `docs\sample_run_log.txt` | One full production run, row counts redacted |

The `.pq` files are the M source of each query, one file per query, in the node's
folder structure. The workbooks themselves do not ship: they hold the data.

---

## How it fits together

```
  ERP / CRM / HRIS exports (CSV)                      Hydra_v2.bas opens the reports
              |
              v
  +-------------------- Phase 1: run_supernode_refresh.py --------------------+
  |  DN_NS_AB_REV        DN_HS_PLMD          DN_HRIS_CoLF                     |
  |  refresh, calc,      refresh, calc,      refresh, calc,                   |
  |  save, read gate     save, read gate     save, read gate                  |
  |                                                                           |
  |  GLOBAL GATE: all three refreshed clean AND every gate cell = 1           |
  +-------------------------------------+-------------------------------------+
                                        | GO
                                        v
  +-------------------- Phase 2: publish.py, publish_col.py ------------------+
  |  stage Revenue.xlsx  ->  validate (ties to node, cell for cell)           |
  |  stage Pipeline.xlsx ->  validate                                         |
  |  stage CoL.xlsx      ->  validate (+ derived monthly and weekly sheets)   |
  |  all staged and valid?  promote all with os.replace : publish nothing     |
  +-------------------------------------+-------------------------------------+
                                        |
                                        v
  PDW (plain-value workbooks)  ->  run_model_chain.py  ->  forecast + statement models
```

Design choices worth knowing before reading the code:

- **The forecast math stays in the workbooks.** Python does orchestration, validation
  and publishing. The forecast methods and their tunables live in Power Query and in
  worksheet parameter tables, where the finance team can see and change them.
- **Raw sources are never transformed.** Each node reads each export once as an
  untouched, connection-only mirror; every transformation is a reference query on
  top. A schema change in an export shows up in one place.
- **Publish by fresh-create, never by editing the target.** Opening an existing
  feature-rich workbook and saving it back is where corruption comes from. Building a
  new file of plain values and swapping it in has nothing to corrupt.
- **Excel is acquired by shell launch and window-handle attach.** Since a September
  2026 Office update, a shell-launched Excel often never registers in the Running
  Object Table, so the usual `GetActiveObject` route fails. `lib\excel_com.py` still
  tries it first, then opens a small anchor file in `%TEMP%` through the shell and
  attaches to that workbook's window directly. The docstring of `open_excel` records
  why, and why `DispatchEx` is not the answer.

---

## Proof you can run here

`test_w_col_spread.py` needs pandas, openpyxl and xlsxwriter: no Excel, no data.

```
cd 02_Scripts\00_Node_Orchestrator
py -m pip install pandas==3.0.2 openpyxl==3.1.5 xlsxwriter==3.2.9
py test_w_col_spread.py
```

It runs twelve checks: eight frozen placement fixtures for the weekly spread (expected
rows hand-derived from a calendar, not generated by the code under test), three
validator checks (positive, negative, blank key) and one round-trip through `.xlsx`
that confirms the row conversion does not round or retype values (it writes with
openpyxl, not the publisher's xlsxwriter path). The placement and
validator checks also run at publish startup, so a regression aborts the publish
before anything is staged.

Two mutations show it guards the two known traps:

| Mutation | Result |
|---|---|
| Clip contractor windows to their start and termination dates | 2 fixtures fail |
| Remove the employee clamp to start and termination dates | 3 fixtures fail |

Everything else needs the workbooks and Excel, which is what the run log is for.

---

## Running it against real workbooks

Requirements: Windows, desktop Excel, Python 3 with the packages in
`02_Scripts\00_Node_Orchestrator\requirements.txt` (pywin32, pandas, openpyxl,
xlsxwriter). Set the roots in the two `paths.py` files, the `C:\FPA` paths in each
node's `Source\*.pq` and `Holiday_Calendar.pq`, and `RUNNERS_DIR` in `Hydra_v2.bas`.

- **`run_cerberus.cmd`**: refresh, gate, publish. Exit `0` published; `10` / `20`
  Phase 1 preflight or refresh error; `30` gate held; `40` publish refused; `50`
  partial promote (reconcile). Every non-zero code except `50` leaves the warehouse
  unchanged.
- **`py run_cerberus.py --no-publish`**: refresh and gate only.
- **`py run_cerberus.py --publish-only`**: skip Phase 1 (no refresh, no Excel, no live
  gate) and publish the nodes as they sit on disk. The two-phase commit, the round-trip
  validation and the self-test still run. Use it only when the nodes are already
  freshly refreshed and gate-clean.
- **`py run_supernode_refresh.py --preflight`**: check the nodes are present and not
  open; launches nothing.
- **`run_model_orchestrator.cmd`**: after a publish, refresh the revenue forecast
  model and then the statement roll-up that reads it from disk.

`Hydra_v2.bas` assumes the runners sit in `C:\FPA\03_Cerberus\01_Runners\`
(`RUNNERS_DIR`). Its `Run_HS_Opp` button calls `run_hs_opp.cmd`, the runner for the
CRM pull in the separate `hubspot-opportunities-pull` repository.

---

## License

MIT. See `LICENSE`.
