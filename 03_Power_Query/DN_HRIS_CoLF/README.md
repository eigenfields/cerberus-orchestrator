# DN_HRIS_CoLF: cost-of-labor super node (employee + contractor forecast, GL baselines)

Node reference: the architecture, every query, and the rules fixed during the build,
so the node can be reasoned about or rebuilt without re-deriving the decisions.

---

## 1. What this node does

Produces the monthly cost-of-labor forecast end to end in **one** workbook (`.xlsx`,
no VBA) and publishes the GL labor baselines the forecast is reconciled against.

It reads the HRIS (Deel) worker roster and the NetSuite contractor allocations,
normalizes the roster into a single source-of-truth table, derives per-country employer
burden multipliers from payslips and the GL, and emits two **monthly** cost forecasts:

- **`m_fte_fcst`**: employee cost (rate x scale x country burden, calendar-prorated at
  hire and termination), one row per worker x month columns, and
- **`m_ic_fcst`**: contractor cost (rate x allocated hours, or monthly / daily / fixed
  heuristics, plus a GL-reconciling plug), one row per contractor x month columns.

It also publishes three **GL labor baselines**: labor actuals by account
(`COL_ACTUALS`), by practice with contribution-margin % (`COL_BP`), and average
contractor cost of sales by month (`AVG_IC_COS`).

Forecast tunables (burden fallback, contractor plug, horizon) stay **in the workbook**,
not precomputed in Python.

**Unification, the weekly view and publishing are not in this node.** They run in the
orchestrator's Phase 2 (`publish_col.py`), which reads this node's tables, combines
`m_fte_fcst` and `m_ic_fcst` into `m_col_fcst`, derives `w_col_fcst`, and writes
`CoL.xlsx`. See section 5.

---

## 2. Data flow

```
RAW SOURCES  (Source\  -- connection-only CSV mirrors, untouched; the schema-drift anchor)
  HLV_PR_RSTR.csv     -> HLV_PR_RSTR      HRIS roster + lifecycle + capacity   (24 cols)
  HLV_PR_IC_Labor.csv -> HLV_PR_IC_Labor  NetSuite contractor allocations      ( 7 cols)
  MCIS_CoL.csv        -> MCIS_CoL         monthly consolidated IS, labor accounts
  CIS_BP.csv          -> CIS_BP           consolidated IS by practice (shared with DN_NS_AB_REV)

ANCILLARY  (Ancillary\  -- the tunable surface: live workbook tables + 1 external book)
  Params   CARL   FX_Rates   BF_legend        (Excel.CurrentWorkbook live tables)
  Holiday_Calendar.xlsx -> hol_cal            (external; working-day engine)

STAGING + BURDEN  (Staging\)
  HLV_PR_RSTR     -> EMP_DTL          roster source of truth; referenced 3x
  HLV_PR_IC_Labor -> NS_EXCL_LIST     distinct NetSuite contractors -> exclusion key
  MCIS_CoL + CARL -> GL_Benefits  --\
  EMP_DTL (payslips) --------------- +--> Statutory_Rates   per-GEO Multiplier + Tax_Multiplier

FORECASTS  (Forecasts\  -- terminal monthly outputs)
  EMP_DTL (minus NS_EXCL contractors) + FX_Rates + Statutory_Rates -> m_fte_fcst
  HLV_PR_IC_Labor + EMP_DTL + FX_Rates                             -> m_ic_fcst

GL BASELINES  (General Ledger\  -- terminal; published to the PDW)
  MCIS_CoL + CARL -> COL_ACTUALS   labor actuals by account (prior + current fiscal year)
  CIS_BP   + CARL -> COL_BP        labor actuals by practice + CM %  (current fiscal year)
  MCIS_CoL        -> AVG_IC_COS    average contractor cost of sales by month + MoM delta
```

**Dependency rule:** each raw source is read once, as a connection-only CSV mirror; all
transformation lives in reference queries. `EMP_DTL` is the single roster source of
truth: `m_fte_fcst`, `m_ic_fcst` and `Statutory_Rates` all reference it query to query,
never through a worksheet copy.

---

## 3. Query reference

| Folder \ File | Query | Role | Reads | Grain |
|---|---|---|---|---|
| `Source\HLV_PR_RSTR.pq` | `HLV_PR_RSTR` | Raw HRIS roster, 24 cols, UTF-8. **Connection-only, untouched.** | `HLV_PR_RSTR.csv` | worker |
| `Source\HLV_PR_IC_Labor.pq` | `HLV_PR_IC_Labor` | Raw NetSuite contractor allocations, 7 cols. **Connection-only.** | `HLV_PR_IC_Labor.csv` | EID x month line |
| `Source\MCIS_CoL.pq` | `MCIS_CoL` | Raw monthly consolidated IS, labor accounts. **Connection-only.** | `MCIS_CoL.csv` | GL line |
| `Source\CIS_BP.pq` | `CIS_BP` | Raw consolidated IS by practice, 6 cols. **Shared with DN_NS_AB_REV.** | `CIS_BP.csv` | IS-by-practice line |
| `Ancillary\HRIS_CoLF_Parameters.pq` | `Params` | Live parameter table, cols `Params / Date / Figure`, lowercase keys. | live table `Params` | key |
| `Ancillary\CARL.pq` | `CARL` | GL account to {Census, H1, H2, Burden_Flag} map, keyed on `Acct_No`. | live table `CARL` | GL account |
| `Ancillary\FX_Rates.pq` | `FX_Rates` | Spot FX lookup (ISO to USD). | live table `FX_Rates` | currency |
| `Ancillary\` (table) | `BF_legend` | Static legend for `Burden_Flag` (0 / 1 / 2, section 4.7). | live table | legend |
| `Ancillary\Holiday_Calendar.pq` | `hol_cal` | US federal holidays for the working-day engine. **Connection-only, external.** | `Holiday_Calendar.xlsx` | date |
| `Staging\EMP_DTL v2.pq` | `EMP_DTL` | **Roster source of truth.** Current-year active filter; unifies pay rate, currency and pay scale across employee and contractor columns; normalizes blank `Worker Type` (4.1). | `HLV_PR_RSTR` | worker |
| `Staging\NS_EXCL_LIST v2.pq` | `NS_EXCL_LIST` | Distinct NetSuite contractors with allocations; routes heads present in both systems to the contractor forecast. | `HLV_PR_IC_Labor` | contractor |
| `Staging\GL_Benefits.pq` | `GL_Benefits` | US benefit-to-tax ratio from the GL (benefit accounts over employer-tax accounts); back-solves the US benefit lift. | `MCIS_CoL` + `CARL` | one US row |
| `Staging\Statutory_Rates.pq` | `Statutory_Rates` | **Per-GEO employer burden:** `Multiplier` (full) and `Tax_Multiplier` (tax only) from payslips x the GL benefit lift. Recomputed every refresh. | `EMP_DTL` + `GL_Benefits` | GEO |
| `Forecasts\m_fte_fcst.pq` | `m_fte_fcst` | **Employee monthly cost forecast:** base monthly USD x applied multiplier, prorated at hire and termination, spread to month columns. | `EMP_DTL`, `NS_EXCL_LIST`, `FX_Rates`, `Statutory_Rates`, `hol_cal` | worker x month |
| `Forecasts\m_ic_fcst.pq` | `m_ic_fcst` | **Contractor monthly cost forecast:** rate x allocated hours (or monthly / daily / fixed heuristics) x (1 + `ic_plug`). | `HLV_PR_IC_Labor`, `EMP_DTL`, `FX_Rates` | contractor x month |
| `General Ledger\COL_ACTUALS.pq` | `COL_ACTUALS` | GL labor actuals by account, CARL-mapped, non-labor accounts dropped. **Published.** | `MCIS_CoL` + `CARL` | period x account |
| `General Ledger\COL_BP.pq` | `COL_BP` | GL labor actuals by **practice** with common-size `CM %`. **Published.** | `CIS_BP` + `CARL` | period x account x practice |
| `General Ledger\Avg_COS.pq` | `AVG_IC_COS` | Average contractor cost of sales by month with MoM delta. **Published.** (Load the query as `AVG_IC_COS`.) | `MCIS_CoL` | month |

---

## 4. Conventions and rules

### 4.1 Blank `Worker Type` is treated as "Person Without a Contract"
`EMP_DTL` refills a blank or null `[Worker Type]` with the `Person Without a Contract`
label so the employee `Applied Multiplier` resolves; without it, that cohort falls to
`else null` and forecasts at zero.

### 4.2 `Contract Country Code` is the person-level dimension
Use the **person-level** `Contract Country Code` dimension in the roster export. The
codes must be **2-letter ISO** (e.g. `US`): `Statutory_Rates` joins on the code, so a
full country name would miss the join and fall to the default multiplier.

### 4.3 Burden logic (`Applied Multiplier` in `m_fte_fcst`)
By worker type: employees (`PEO`, `EOR`, `Direct Employee`, `Direct Employee Payroll`)
take the country `Multiplier`; `Person Without a Contract` takes the country
`Tax_Multiplier`; `Contractor` takes `1.0` (no burden). Any GEO without a
`Statutory_Rates` row takes `default_multiplier`. `Statutory_Rates` is **dynamic by
design**: it is recomputed from the roster on every refresh and is never pinned to a
stored value. A GEO gets a computed multiplier only if it has payslip data; every other
GEO takes `default_multiplier`.

### 4.4 Parameters
`Params` table, cols `Params / Date / Figure`, lowercase keys:

| Key | Role |
|---|---|
| `default_multiplier` | burden fallback for any GEO without a `Statutory_Rates` row |
| `ic_plug` | contractor GL-reconciling lift, applied as (1 + `ic_plug`) |
| `base_hrs` | hourly-to-monthly conversion (173.33 = 2,080 hours / 12) |
| `annual_divisor` | annual-to-monthly conversion: a **calendar constant** (12), not the horizon |
| `horizon_start` | first month of the spread window |
| `horizon_months` | number of forecast months |
| `filter_date` | roster active-date cutoff |

A 24-month forecast changes `horizon_months` only; `annual_divisor` stays 12, otherwise
salaried cost would halve.

### 4.5 Employee and contractor populations are disjoint
`NS_EXCL_LIST` removes NetSuite-allocated contractors from the employee roster so each
head is forecast once, by the right method: employees by rate x burden x calendar
proration, contractors by rate x that month's allocated hours. The contractor `Type`
column picks up the 4.1 label, but contractor **cost** is unaffected: it keys on
`Pay Scale`, not `Worker Type`.

### 4.6 Contractor cost heuristics
`m_ic_fcst` forecasts by `Pay Scale`: `Monthly` = rate; `Hour` = rate x hours;
`Day` = (hours / 8) x rate; `Fixed Rate` = rate / allocation count; then x
(1 + `ic_plug`). The `List.First([Labor Cost])` in the group is safe because
`Labor Cost` is a rate, constant per contractor. The NetSuite `Type` field (`Hard` /
`Soft`) is not filtered: all allocated hours are summed.

### 4.7 CARL and `Burden_Flag`
`CARL` maps each labor GL account to {Census, H1, H2, Burden_Flag}. `Burden_Flag`:
**0** = statutory employer taxes; **1** = base and contractor compensation plus employer
benefits; **2** = variable or episodic compensation (leave, severance, bonus,
commission). `[Burden_Flag] <> null` in `COL_ACTUALS`, `COL_BP` and `GL_Benefits` is the
"is a labor account" gate. Flag-2 accounts are recorded as raw labor actuals.

### 4.8 Raw-source / reference-query pattern; tunables in the sheet
The four `Source\` queries are untouched connection-only CSV mirrors (the schema-drift
anchor), never transformed or slimmed. `Params`, `CARL` and `FX_Rates` are live
worksheet tables, edited in the sheet, not in M.

---

## 5. Orchestration notes

- **Gate cell:** `Controls!D21` =
  `IF(ROUND(COL_ACTUALS current-year total) = ROUND(COL_BP current-year total), 1, 0)`,
  a by-account versus by-practice cross-check of the same GL labor. The orchestrator's
  global gate reads it before anything publishes.
- **No in-workbook publisher.** Phase 2 (`publish_col.py`) reads the node tables by
  name and builds `CoL.xlsx` (`...\02_Cerebro\01_PDW\Financials\Forecasting\Cost of
  Labor\CoL.xlsx`) with six sheets in this order: `m_col_fcst`, `w_col_fcst`,
  `COL_ACTUALS`, `COL_BP`, `AVG_IC_COS`, `CARL`.
- **`m_col_fcst`** stacks `m_fte_fcst` and `m_ic_fcst` with a `Pop` flag (`FTE` / `IC`)
  so consumers can split the two legs.
- **`w_col_fcst`** spreads each monthly cost across Sunday-ending weeks by Mon-Fri
  working days (minus holidays). Employee windows are clipped to `Start_Date` /
  `Term_Date`; contractor windows always use the full month. Weekly totals reconcile to
  the monthly.
- **One table per sheet.** Each GL baseline is published to its **own** sheet named
  after its node table (`COL_ACTUALS`, `COL_BP`, `AVG_IC_COS`); never pack them onto a
  shared sheet. `Statutory_Rates` is not published.
