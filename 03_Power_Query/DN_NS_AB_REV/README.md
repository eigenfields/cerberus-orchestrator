# DN_NS_AB_REV: revenue super node (T&M + allocation-based forecast)

Node reference: the architecture, every query, and the rules fixed during the build,
so the node can be reasoned about or rebuilt without re-deriving the decisions.

---

## 1. What this node does

Produces the monthly and weekly revenue forecast end to end in **one** workbook, covering
both Time & Materials and allocation-based projects: one Excel open, one refresh, one
publish to the PDW.

It reads the NetSuite billable-time and revenue exports, builds a clean monthly fact
table per project, applies the contract-aware forecast methods (T&M, ARPM, ARPQ,
Milestone) with actuals passing through, and emits:

- a **monthly** forecast (`m_rev_fcst`, PID x month, one practice per project-month),
  which feeds the budget and the revenue forecast model, and
- a **weekly** forecast (`w_rev_fcst`, PID x Sunday-ending week, long format), which
  feeds weekly reporting on the same Sunday grid as the pipeline node's
  `w_backlog_fcst`.

It also publishes the **GL revenue baselines** (actuals by account, by month and by
practice) that the downstream forecast model blends the node forecast against.

Forecast-method math and tunables stay **in the workbook**, not precomputed in Python.

---

## 2. Data flow

```
RAW SOURCES  (Source\  -- connection-only CSV mirrors, untouched; the schema-drift anchor)
  HLV_PR_BA.csv  -> HLV_PR_BA   billable time + allocations   (19 cols)
  RBC.csv        -> RBC         revenue by client             ( 9 cols)
  MCIS.csv       -> MCIS        monthly consolidated IS       ( 5 cols)
  CIS_BP.csv     -> CIS_BP      consolidated IS by practice   ( 6 cols)

ANCILLARY  (Ancillary\  -- the tunable surface: live workbook tables + 1 external book)
  FX_Rates   Rate_Cards   Contract_Dim        (Excel.CurrentWorkbook live tables)
  Holiday_Calendar.xlsx -> hol_cal            (external; working-day engine)

FORECAST CHAIN  (Economic Revenue Factoring\  +  Data Tables\)
  HLV_PR_BA --> m_ba_etl      ------------------------------+
                (uses Rate_Cards, FX_Rates, Contract_Dim)   |
                                                            v
  RBC --> erf_etl  --\                                 m_rev_fcst  -->  w_rev_fcst
  RBC --> m_erf    ---+-- merge on PID / PID+REV_MONTH -->  "Allocation      weekly LONG,
  Contract_Dim ------/                                     Based Forecast"  Sunday-ending,
                                                           monthly,         working-day
                                                           PID x month      spread of the
                                                           x practice       monthly forecast

GL BASELINES  (General Ledger\  -- terminal outputs; published to the PDW and blended
               by the downstream forecast model, not consumed inside this node)
  MCIS   -> GL Actuals (Revenue)   ARBM   ARBA   MARBA
  CIS_BP -> RBP
```

**Dependency rule:** every query references the one upstream of it, query to query
(for example, `m_rev_fcst` reads `m_ba_etl`, not a worksheet table). Each raw source is
read once; all transformation lives in reference queries. The chain is
`HLV_PR_BA -> m_ba_etl -> m_rev_fcst -> w_rev_fcst`, with `erf_etl` and `m_erf` (both
off `RBC`) and `Contract_Dim` merged into `m_rev_fcst`.

---

## 3. Query reference

| Folder \ File | Query | Role | Reads | Grain |
|---|---|---|---|---|
| `Source\HLV_PR_BA.pq` | `HLV_PR_BA` | Raw NetSuite billable time + allocations. `QuoteStyle.Csv`, 19 cols, UTF-8. **Connection-only, untouched.** | `HLV_PR_BA.csv` | daily billable lines |
| `Source\RBC.pq` | `RBC` | Raw revenue by client. 9 cols. **Connection-only.** | `RBC.csv` | GL revenue lines |
| `Source\MCIS.pq` | `MCIS` | Raw monthly consolidated income statement. 5 cols, Windows-1252. **Connection-only.** | `MCIS.csv` | IS lines |
| `Source\CIS_BP.pq` | `CIS_BP` | Raw consolidated income statement by practice. 6 cols, Windows-1252. **Connection-only.** | `CIS_BP.csv` | IS-by-practice lines |
| `Ancillary\FX_Rates.pq` | `FX_Rates` | Spot FX lookup (ISO to USD). Drops the Excel data-type `Pair` column. | live table `FX_Rates` | `FX Rate` / `LookUp` |
| `Ancillary\Rate_Cards.pq` | `Rate_Cards` | Average rate per `Price` label; prices the text or blended price levels NetSuite cannot. | live table `Rate_Cards` | `Price` / `Avg Rate` |
| `Ancillary\Contract_Dim.pq` | `Contract_Dim` | T&M trigger (`Forecast Flag`) + `Forecast_Method` per contract type. | live table `Contract_Dim` | contract type |
| `Ancillary\Holiday_Calendar.pq` | `hol_cal` | US federal holidays for the weekly working-day engine. | `...\01_PDW\Ancillary\Holiday_Calendar.xlsx` | `h_date` / `h_dow` / `holiday` |
| `Economic Revenue Factoring\erf_etl.pq` | `erf_etl` | **Project baseline** off RBC: `FMRB`, `LMRB`, `Ttl_Rev_Rec`, `ActiveMonths`, `LMRB_Rev`, `ActiveQuarters`, `ARPM`, `ARPQ`. Drops the `- No Entity -` and intercompany lines. | `RBC` | PID |
| `Economic Revenue Factoring\m_erf.pq` | `m_erf` | **Monthly actuals** off RBC: `MonthNetRev` per PID x period (same front end as `erf_etl`, different grain). | `RBC` | PID x period |
| `Economic Revenue Factoring\m_ba_etl.pq` | `m_ba_etl` | **The T&M / billable-allocation ETL.** Billable only, FX- and rate-card-normalized, `EST_REV1 = HRS x RATE(USD)`. `PRACTICE` folded with `List.First`; Experience rolled into Consulting at the row level (section 4.1). | `HLV_PR_BA` | **PID x REV_MONTH** |
| `Data Tables\m_rev_fcst.pq` | `m_rev_fcst` | **The monthly forecast.** Merges `erf_etl`, `Contract_Dim` and `m_erf` onto `m_ba_etl`; derives `Completion_Pct`, `Remaining_TCV`, `Months_Remaining`, `FCST_REV`, `FCST_TYPE`. | `m_ba_etl` | PID x REV_MONTH |
| `Data Tables\w_rev_fcst.pq` | `w_rev_fcst` | **The weekly forecast** (long). Working-day spread of each monthly `FCST_REV` into Sunday-ending weeks; reconciles to the monthly to the penny. | `m_rev_fcst` | PID x week |
| `General Ledger\GL Actuals (Revenue).pq` | `GL Actuals (Revenue)` | Prior- and current-year GL revenue actuals, accounts `40*`, cleaned names. | `MCIS` | period x account |
| `General Ledger\ARBM.pq` | `ARBM` | Total revenue baseline by **month** (`Avg_Rev`, `MoM_Delta`, January wraps to December). | `MCIS` | month |
| `General Ledger\ARBA.pq` | `ARBA` | Average revenue **by account** + common-size `Rev_%`. | `MCIS` | account |
| `General Ledger\MARBA.pq` | `MARBA` | Monthly average revenue **by account** (account-level seasonality + `MoM_Delta`). | `MCIS` | month x account |
| `General Ledger\RBP.pq` | `RBP` | **GL revenue actuals by practice**, the reconciliation truth set. Excludes `- None -` and `Experience`. | `CIS_BP` | period x practice |

---

## 4. Conventions and rules

### 4.1 Practice handling: `List.First` fold + Experience-to-Consulting roll-up
The T&M fold groups to **PID x REV_MONTH**, carrying `PRACTICE` with `List.First` and
`HRS` with `List.Sum`, so one practice is stamped per project-month. The one deliberate
practice transform is a **row-level roll-up** before the fold: any `Experience` row is
relabelled `Consulting`. Doing it at row level means the practice a project lands in
never depends on the CSV's row order.

**Why not split each project-month across its delivering practices.** A per-practice
"hours-share" split would surface `Experience` as its own
practice row, but the downstream forecast model sums the node forecast only over the
practice labels it carries (Consulting and Engineering; Managed Services comes from
GL). Every Experience-labelled dollar would fall out of the forecast. Rolling
Experience into Consulting keeps that revenue inside a label the model actually sums.
Because the grain is one row per project-month, there is no share column and no
apportionment step anywhere in the node.

### 4.2 Forecast-method guards (`m_rev_fcst`)
`FCST_REV` resolves in this order (first match wins):
1. **Actuals pass-through:** `REV_MONTH <= LMRB` with booked `MonthNetRev` returns
   `MonthNetRev`. Actuals pass **regardless of current status** (they happened).
2. **Tentative** status is excluded from the **forward** forecast (`null`); its
   historical actuals still pass through branch 1.
3. **Pre-start gate:** no revenue before `PROJECT_START`.
4. **T&M:** `EST_REV1`, clipped at `PROJECT_END`.
5. **ARPM / ARPQ / Milestone:** `Remaining_TCV / Months_Remaining`, each guarded for
   null or non-positive `Remaining_TCV` and `Months_Remaining`, clipped at
   `PROJECT_END`.

`FCST_TYPE` tags each row `Actual` (`REV_MONTH <= LMRB`) or `Forecast`. `Remaining_TCV`
treats a null `Ttl_Rev_Rec` as zero, so contracted-but-unbilled projects still flow
their full contract value.

### 4.3 `m_ba_etl` is connection-only
`m_ba_etl` loads **connection-only** (no worksheet table). Nothing outside the node
reads it; consumers read `m_rev_fcst`.

### 4.4 Raw-source / reference-query pattern
The four `Source\` queries are **untouched connection-only CSV mirrors**: the
schema-drift anchor. They are never transformed or slimmed. All ETL lives in the
reference queries downstream, so one daily source can feed any grain or view.

### 4.5 Tunables: what lives in the sheet and what lives in M
`FX_Rates`, `Rate_Cards` and `Contract_Dim` are **live worksheet tables**
(`Excel.CurrentWorkbook`). Rate cards, FX spots and the per-contract `Forecast Flag` /
`Forecast_Method` are edited in the sheet, not in code. `Contract_Dim` decides T&M
versus not, and which non-T&M method a contract uses; adding a contract type is a sheet
edit. Two things are set in the M instead: the fiscal-year filter in
`GL Actuals (Revenue)` (update it at year-end) and the revenue-account lists in `ARBA`,
`ARBM` and `MARBA` (update them when the chart of accounts changes).

### 4.6 Weekly: working-day spread, Sunday-ending (same grid as the pipeline node)
`w_rev_fcst` distributes each monthly `FCST_REV` across the weeks that overlap its
calendar month, weighted by the **Mon-Fri working days (minus holidays)** that fall
**inside that month**, so the weekly dollars reconcile to the monthly to the penny. The
week **frame** is Mon to Sun, labelled by its **Sunday** (`week_end`, a real date
serial, so weekly reporting can `SUMIFS` by date); the **count** inside the week is
Mon-Fri. It uses the same `NetWorkDays` engine and Sunday grid as the pipeline node's
`w_backlog_fcst`, so both weeklies line up. Weeks with no overlap are dropped, so every
row carries real dollars.

### 4.7 PID normalization and intercompany exclusion
Every query that reads a NetSuite PID strips a stray leading `;`
(`Text.TrimStart(_, ";")`) so the join key is canonical. `erf_etl` and `m_erf` drop the
`- No Entity -` line and the intercompany customer `IC_Halvern, LLC` (exact match),
which are GL detail, not client revenue.
`m_ba_etl` keeps **billable time only** (`TIME_CLASS = "Billable"`, which drops PTO).

### 4.8 GL baseline account scope (by design)
Each GL baseline filters to the revenue accounts it is designed to summarize; the
account set differs by table because each answers a different question (total by month,
by account, account seasonality, by practice). The account lists are set in each
query's M: do not "reconcile" them across tables.

---

## 5. Orchestration notes

- **Gate cell:** `Controls!D8`, the all-green checksum the orchestrator reads before
  publishing.
- **Publish target:** `...\02_Cerebro\01_PDW\Financials\Forecasting\Revenue\Revenue.xlsx`
  (seven sheets, written by `publish.py`). Node outputs are value-copied in; keep the
  node workbook intact.
