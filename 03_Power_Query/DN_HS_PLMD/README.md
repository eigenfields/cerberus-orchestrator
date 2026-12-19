# DN_HS_PLMD: HubSpot pipeline forecast node

Node reference: the architecture, every query, and the rules fixed during the build,
so the node can be reasoned about or rebuilt without re-deriving the decisions.

---

## 1. What this node does

Rebuilds the pipeline backlog forecast after a **Pipedrive to HubSpot** CRM migration.
It reads the HubSpot opportunity export (`hs_opp.csv`), builds a clean fact table,
filters to the live **qualified** pipeline (Open + Tentative only), and spreads
**probability-weighted** backlog revenue across two horizons:

- a **monthly** forecast (feeds the budget), and
- a **weekly** forecast (feeds weekly reporting).

Posterior-probability math stays **in the workbook** (the tunable surface), not
precomputed in Python.

**Source export.** `hs_opp.csv` is written by the HubSpot pull published separately as
`hubspot-opportunities-pull`. This node expects a 46-column export; the published pull
emits 44 columns (it omits the lead-stage flags `reached_iql` and `reached_mql`). To run
this node against it, set `Columns=44` in `hs_opp_source.pq` and remove those two names
from the column lists in `hs_opp_source`, `Pipeline_Overview`, `Qualified_Pipeline_v2`,
`PoP`, `DRTN` and `Lead Source`.

---

## 2. Data flow

```
hs_opp.csv   (Python pull -> 02_Cerebro\03_Source\DN_HLV_PR\crm_pipeline\hs_opp.csv; 46 snake_case cols)
  |
  +-- hs_opp .................. Source\        typed source, 46 cols (QuoteStyle.Csv)
        |
        +-- Pipeline_Overview .. Data Tables\   CORE FACT TABLE, 50 cols (derives dims + weighted_tcv)
             |     uses: PoP (weighted_tcv), FX lookup (tcv), Lead_Source (bucket)
             |
             +-- Qualified_Pipeline  Data Tables\  live qualified universe (Open + Tentative)
                  |     uses: Tentative_Deals_v2 (rescue LOJ), DRTN (date-fill)
                  |
                  +-- m_backlog_fcst  Data Tables\  MONTHLY forecast (WIDE, calendar-day, 24 mo)
                  +-- w_backlog_fcst  Data Tables\  WEEKLY forecast  (LONG, working-day, 52 wk)
                        uses: hol_cal (working-day engine) + Params (week_anchor, horizon_weeks)
```

**Dependency rule:** `DRTN` reads `Pipeline_Overview` (upstream of `Qualified_Pipeline`),
so the date-fill never depends on its own output (no circular reference); `PoP` reads
the typed source directly. Both forecasts read `Qualified_Pipeline`.

---

## 3. Query reference

| File | Query name | Role | Reads |
|---|---|---|---|
| `Source\hs_opp_source.pq` | `hs_opp` | Types all 46 columns of `hs_opp.csv`. Uses `QuoteStyle.Csv`: Excel's default of `None` turns an embedded newline into a phantom row. | `hs_opp.csv` |
| `Ancillary\hs_plmd_params.pq` | `Params` | Connection-only read of the worksheet `Params` table: `Params` (text) / `Date` (date) / `Figure` (Int64). The node's tunable constants live here, in the sheet. | sheet `Params` |
| `Ancillary\Holiday_Calendar.pq` | `hol_cal` | US federal holidays (validated against OPM). Columns `h_date` (date) / `h_dow` (Int64) / `holiday` (text). Feeds the working-day engine. | `Holiday_Calendar.xlsx` |
| `Ancillary\Lead Source.pq` | `Lead_Source` | Lead-source bucketing lookup, producing `lead_source_bucket` in `Pipeline_Overview`. | typed source |
| `Source\Tentative_Deals_v2.pq` | `Tentative_Deals` | NetSuite CSV pre-filtered to Status = "Tentative" with no actual work; strips the "PR" prefix off the PID. Feeds the tentative rescue in `Qualified_Pipeline`. | `Tentative_Deals.csv` |
| `Ancillary\DRTN.pq` | `DRTN` | Median days-to-close and median duration **by relationship type** (Won deals only; median, because durations are log-normal). Feeds the date-fill in `Qualified_Pipeline`. | `Pipeline_Overview` |
| `Ancillary\PoP.pq` | `PoP` | Posterior P(Win \| reached stage) per (stage, relationship type), with the Won-reached-all override (section 4.9). Weights `weighted_tcv`. | typed source |
| `Data Tables\Pipeline_Overview.pq` | `Pipeline_Overview` | Core fact table. Derives `practice_primary`, `sub_practice`, `tcv` (FX-adjusted), `weighted_tcv` (via `PoP`), `drtn`, `client_type`, `lead_source_bucket`. 50 columns. | typed source |
| `Data Tables\Qualified_Pipeline_v2.pq` | `Qualified_Pipeline` | Live qualified universe (Open + Tentative). Funnel filter, drop immaterial columns, tentative rescue, unify status, status gate, `DRTN` merge, date normalization, final order. | `Pipeline_Overview` |
| `Data Tables\m_backlog_fcst.pq` | `m_backlog_fcst` | **Monthly** backlog forecast. Wide. Calendar-day pro-rata, 24-month horizon. | `Qualified_Pipeline` |
| `Data Tables\w_backlog_fcst.pq` | `w_backlog_fcst` | **Weekly** backlog forecast. Long. Working-day pro-rata, 52-week horizon, Sunday-ending labels. | `Qualified_Pipeline` |

---

## 4. Conventions and rules

### 4.1 Naming
- **snake_case everywhere.** No spaces and no capitals in column names.
- `est_end_date` is the **delivery end** (estimated completion date), deliberately
  **not** a close date: duration is completion minus start, which shows it is a delivery
  date.
- Two close dates stay **separate**: `close_date` (actual Won/Lost) and `expected_close`
  (forecast, Open). The explicit names are the guardrail; the node reads a different
  column per branch. Do **not** collapse them.

### 4.2 Working-day versus calendar-day spread
- **Weekly (`w_backlog_fcst`) spreads over working days:** Mon-Fri minus holidays, via a
  `NetWorkDays` function keyed on `hol_cal[h_date]`. Revenue never earns on a weekend;
  this matches the weekly reporting and the revenue forecast.
- **Monthly (`m_backlog_fcst`) spreads over calendar days**
  (`totalDays = end - start + 1`).
- These are **deliberately different methods for different uses**, not an oversight.
  The two weight multi-month deals slightly differently; if the weekly must ever roll up
  to the monthly budget, choose the reconciliation method at that point.

### 4.3 Week ending = Sunday (frame versus count)
The weekly reporting workbook labels every week by its **Sunday**, seven days apart, so:

- The week **frame** is **Mon to Sun**, labelled by its **Sunday**
  (`week_end` = Monday of the week + 6). That aligns the weekly forecast with the
  reporting workbook's by-date `SUMIFS` columns.
- The **count** inside each week is **Mon-Fri** (the money). The Sunday label does
  **not** change the dollars.
- **Why Sunday, not Friday:** a full seven-day week **tiles the calendar with no gaps**,
  so events timestamped on **any** day (weekend-dated close dates, AR snapshots) always
  land in a week. A Mon-Fri label would orphan weekend-dated events. For the backlog
  forecast itself the choice is label-only.

### 4.4 `week_anchor` is month-fixed (data-loss prevention)
`week_anchor` = the **first Monday on or after the 1st of the current month**. It holds
for the whole month and rolls only when the month changes.

- **Why not a rolling weekly anchor:** a month-end snapshot of the weekly can only
  capture what the node **outputs** when it runs. A rolling anchor would drop earlier
  weeks from the node's output **before** a snapshot was taken: silent data loss. A
  month-fixed anchor keeps the full current month in the output.
- **Set by hand, once a month: `week_anchor` is a typed value in the `Params` table,
  not a `TODAY()` formula.** A live formula would roll on its own on the 1st, the moment
  the workbook recalculates. A typed value changes only when someone deliberately rolls
  it at month change, after any month-end snapshot is taken.
  **Rule: first Monday on or after the 1st**; when the 1st is a Monday, the anchor
  is the 1st. Examples: Nov 2026 `2026-11-02`, Dec `2026-12-07`, Jan 2027 `2027-01-04`,
  Feb `2027-02-01`.

### 4.5 Wide (monthly) versus long (weekly): built by use case
- **Monthly stays wide** (`Rev_MMM_yyyy` columns): drag-right `SUMIFS` for the budget,
  and you **see each deal's revenue run-off** across its row.
- **Weekly goes long:** one row per deal per active week, with columns for the
  dimensions, `total_wd`, **`week_end`** (Sunday, a true date) and **`rev`**. No
  `week_start`.
- **Why long for weekly:** (a) Power Query column headers are **always text**, so a wide
  weekly can never carry a true date header, while a long `week_end` column is a real
  date serial that by-date `SUMIFS` can match; (b) it is **append-friendly**: a
  month-end snapshot just appends the month's rows, tagged.

### 4.6 Weekly mechanics
- **Weeks with no overlap are dropped.** The long table only emits deal-weeks with Mon-Fri
  working overlap greater than zero, so every row carries real dollars.
- **`total_wd`** is each deal's total working days, computed **once** (outside the
  52-week pass, for speed). It stays in the output as **audit scaffolding**: a deal's
  summed `rev` divided by `weighted_tcv` should equal its in-window working days divided
  by `total_wd`.
- Allocation = `weighted_tcv * (working days this week / total_wd)`, guarded for a null
  `weighted_tcv` and for `total_wd = 0`.

### 4.7 Params table
Keys are **lowercase snake_case**. Values live in the sheet; the type column (`Date` or
`Figure`) depends on the key:

| Key | Column | Meaning |
|---|---|---|
| `start_date` | Date | forecast window start (monthly horizon filter) |
| `end_date` | Date | forecast window end (monthly horizon filter) |
| `horizon_start` | Date | first month the monthly loop builds from |
| `horizon_months` | Figure | monthly horizon length (24) |
| `week_anchor` | Date | first Monday of the current month (weekly frame); **manual entry, changed monthly, not a formula** (section 4.4) |
| `horizon_weeks` | Figure | weekly horizon length (52) |
| `current_start` | Date | current close-rate window start (read by `PoP`) |
| `current_end` | Date | current close-rate window end |
| `prior_start` | Date | prior close-rate window start; `PoP` pools current + prior |
| `prior_end` | Date | prior close-rate window end |

- `Figure` is typed **Int64 at the source** (`hs_plmd_params.pq`). **Never re-cast it in
  a consumer:** fix the root, not downstream. Consumers guard the date keys with
  `Date.From`.
- Tunable constants belong **in the sheet**, never hardcoded in M.

### 4.8 Column retention
- `Qualified_Pipeline` **keeps** `expected_close`, `days_to_close`, `drtn` (median by
  type, not the deal's own), `created_on`, `close_date`, `days_in_*`, `sell_rate`,
  `est_hours` and `pv_*` **by design**, for downstream lead-generation analysis.
- **Both forecasts drop** the owner, lead, date, duration, rate and hours columns in
  their own `Drop Immaterial Cols` step (right after the source, before the spread
  loop), because a narrow table makes the loop faster. The `pv_*` practice values stay,
  along with `start_date`, `est_end_date`, `weighted_tcv` and the dimensions.

### 4.9 Data-quality rules
- **Blank-organization `client_type` guard:** `[organization] <> null` alone lets empty
  strings through, and organization-less leads would then match each other's Won history
  and be labelled "Existing". Guard with `and [organization] <> ""` in **both** the
  Won-history filter and the prior-win check (in M, `""` is not null).
- **Date normalization (`Qualified_Pipeline`):** `norm_start = start_date ?? expected_close`.
  `est_end = est_end_date ?? (norm_start + med_drtn)`, **but the real end is trusted only
  when `est_end_date > norm_start`**: an end before the start is bad data (for example, a
  renewal entered with the prior term's end date), and the guard reroutes it to
  `start + med_drtn`.
- **`DRTN` uses the median, not the mean,** because durations are log-normal.
- **`PoP` Won-reached-all override:** a Won deal reached every stage by definition, so
  every Won deal counts in every stage denominator; Lost deals use their `reached_*`
  flag. IQL and MQL are not used here; they live on the HubSpot Lead object.
- **No relationship-type or TCV guard in `Qualified_Pipeline`:** its only row filters
  are `object = "deal"`, `stage <> "On Hold"` and the status gate (Open or Tentative).
  Value sanity is pushed to the forecast: a **negative** `tcv` is the only poison, and `0`
  is inert. A blank relationship type handles itself (no `PoP` match gives
  `weighted_tcv = 0`, so it contributes nothing while still showing in unweighted
  counts).

---

## 5. Orchestration notes

- **Gate cell:** `Controls!E22`, read by the orchestrator's global gate.
- **Publish target:** `...\02_Cerebro\01_PDW\Pipeline\Pipeline.xlsx` (four sheets:
  `Pipeline_Overview`, `Qualified_Pipeline`, `m_backlog_fcst`, `w_backlog_fcst`).
