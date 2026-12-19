r"""
CoLF derived-sheet builder (Phase 2, the derived half of CoL.xlsx).

m_col_fcst = pandas unify of the refreshed node tables m_fte_fcst + m_ic_fcst,
with the load-bearing Pop flag (FTE/IC). FULLY DYNAMIC:
  - rows   = whatever the two node tables hold (shrinks with filter_date
             terminations, grows with new hires) -- never a hardcoded count.
  - months = every column matching <Mon>_<YYYY>, carried through as-is in order
             (12 or 24 per horizon_months, shifted if horizon_start changes)
             -- detected at runtime, never counted.
The only thing fixed is the NAMED dim contract, which is validated so a real
schema drift fails loud instead of silently mis-shaping the output.

Final column order:  [15 dims] + Pop + Mthly_Base + Mthly_Burden + [months]
IC rows carry blank (None) Mthly_Base/Mthly_Burden.

"""

import os
import sys
import math
import datetime
import calendar
import time
import openpyxl
import pandas as pd
from openpyxl.utils import range_boundaries

THIS_DIR = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, THIS_DIR)
import paths
import fast_write

NODE_PATH = {label: path for (label, path, _s, _c) in paths.SUPER_NODES}

# --- the fixed NAMED contract (NOT counts) ---
DIM_CONTRACT = ["Entity", "Group", "EID", "Asset", "Status", "Type", "Start_Date",
                "Term_Date", "Title", "GEO", "Practice", "Dept", "Disc",
                "Pay Rate USD", "Pay Scale"]
FTE_ONLY = ["Mthly_Base", "Mthly_Burden"]
_MONTHS = {"Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"}


def is_month(c):
    """True for a <Mon>_<YYYY> forecast column -- the dynamic month detector."""
    if not isinstance(c, str):
        return False
    p = c.split("_")
    return len(p) == 2 and p[0] in _MONTHS and p[1].isdigit() and len(p[1]) == 4


def read_table_df(node_path, table_name):
    """A node ListObject -> DataFrame of CACHED (post-refresh) values."""
    wb = openpyxl.load_workbook(node_path, data_only=True)
    try:
        for ws in wb.worksheets:
            if table_name in ws.tables:
                c1, r1, c2, r2 = range_boundaries(ws.tables[table_name].ref)
                data = [[ws.cell(row=r, column=c).value for c in range(c1, c2 + 1)]
                        for r in range(r1, r2 + 1)]
                return pd.DataFrame(data[1:], columns=data[0])
    finally:
        wb.close()
    raise KeyError(f"table {table_name!r} not found in {node_path}")


def build_m_col_fcst(node_path):
    """Unify m_fte_fcst + m_ic_fcst -> m_col_fcst DataFrame. Returns (df, meta)."""
    fte = read_table_df(node_path, "m_fte_fcst")
    ic = read_table_df(node_path, "m_ic_fcst")

    fte_months = [c for c in fte.columns if is_month(c)]
    ic_months = [c for c in ic.columns if is_month(c)]
    fte_dims = [c for c in fte.columns if not is_month(c)]
    ic_dims = [c for c in ic.columns if not is_month(c)]

    issues = []
    if fte_dims != DIM_CONTRACT + FTE_ONLY:
        issues.append(f"FTE non-month cols drifted: {fte_dims} != {DIM_CONTRACT + FTE_ONLY}")
    if ic_dims != DIM_CONTRACT:
        issues.append(f"IC non-month cols drifted: {ic_dims} != {DIM_CONTRACT}")

    # ordered union of month columns (identical in practice; robust if not)
    months = list(fte_months)
    for m in ic_months:
        if m not in months:
            months.append(m)

    fte = fte.copy()
    ic = ic.copy()
    fte["Pop"] = "FTE"
    ic["Pop"] = "IC"
    for c in FTE_ONLY:
        if c not in ic.columns:
            ic[c] = None

    order = DIM_CONTRACT + ["Pop"] + FTE_ONLY + months
    m_col = pd.concat([fte.reindex(columns=order), ic.reindex(columns=order)],
                      ignore_index=True)
    return m_col, dict(months=months, n_fte=len(fte), n_ic=len(ic), issues=issues)


def _empty(x):
    """NA-aware emptiness: None, NaN, and NaT all count as empty (pd.isna), as
    does the empty string. NaT/NaN are never == themselves, so comparisons must
    route through here, not ==."""
    try:
        if pd.isna(x):
            return True
    except (TypeError, ValueError):
        pass
    return x == ""


def _eq(a, b):
    a_e, b_e = _empty(a), _empty(b)
    if a_e and b_e:
        return True
    if a_e != b_e:
        return False
    if isinstance(a, bool) or isinstance(b, bool):
        return a == b
    if isinstance(a, (int, float)) and isinstance(b, (int, float)):
        return math.isclose(a, b, rel_tol=1e-9, abs_tol=1e-6)
    # date vs datetime-at-midnight for the same calendar day are equal on round-trip
    da, db = _as_date(a), _as_date(b)
    if da is not None and db is not None:
        return da == db
    return a == b


def validate_m_col_fcst(m_col, node_path):
    """Tie each Pop slice back to its source table; check order, counts, IC blanks."""
    fte_src = read_table_df(node_path, "m_fte_fcst")
    ic_src = read_table_df(node_path, "m_ic_fcst")
    fails = []

    months = [c for c in m_col.columns if is_month(c)]
    order = DIM_CONTRACT + ["Pop"] + FTE_ONLY + months
    if list(m_col.columns) != order:
        fails.append(f"column order mismatch:\n    got {list(m_col.columns)}\n    exp {order}")
    if len(m_col) != len(fte_src) + len(ic_src):
        fails.append(f"row count {len(m_col)} != {len(fte_src)}+{len(ic_src)}")
    if int((m_col['Pop'] == 'FTE').sum()) != len(fte_src):
        fails.append(f"FTE Pop count {(m_col['Pop']=='FTE').sum()} != {len(fte_src)}")
    if int((m_col['Pop'] == 'IC').sum()) != len(ic_src):
        fails.append(f"IC Pop count {(m_col['Pop']=='IC').sum()} != {len(ic_src)}")

    fte_slice = m_col[m_col['Pop'] == 'FTE'].reset_index(drop=True)
    ic_slice = m_col[m_col['Pop'] == 'IC'].reset_index(drop=True)
    for col in fte_src.columns:
        bad = sum(1 for i in range(len(fte_src)) if not _eq(fte_slice[col].iloc[i], fte_src[col].iloc[i]))
        if bad:
            fails.append(f"FTE col {col!r}: {bad} cells differ from source")
    for col in ic_src.columns:
        bad = sum(1 for i in range(len(ic_src)) if not _eq(ic_slice[col].iloc[i], ic_src[col].iloc[i]))
        if bad:
            fails.append(f"IC col {col!r}: {bad} cells differ from source")
    for col in FTE_ONLY:
        nn = int(ic_slice[col].notna().sum())
        if nn:
            fails.append(f"IC col {col!r}: {nn} non-blank (should be all blank)")
    return fails


# ======================================================================
# w_col_fcst -- weekly spread of m_col_fcst
# ======================================================================
_MON_NUM = {"Jan": 1, "Feb": 2, "Mar": 3, "Apr": 4, "May": 5, "Jun": 6,
            "Jul": 7, "Aug": 8, "Sep": 9, "Oct": 10, "Nov": 11, "Dec": 12}
W_DIMS = DIM_CONTRACT + ["Pop", "Month", "week_end", "wk_cost"]


def _as_date(v):
    try:
        if pd.isna(v):
            return None
    except (TypeError, ValueError):
        pass
    if hasattr(v, "year") and hasattr(v, "month") and hasattr(v, "day"):
        return datetime.date(v.year, v.month, v.day)
    # text-typed dates: coerce so the FTE clip is still honored (a drifted HRIS/PQ
    # feed that types Start/Term/h_date as text must not silently skip clipping).
    if isinstance(v, str):
        s = v.strip()
        if s:
            try:
                return datetime.date.fromisoformat(s[:10])
            except ValueError:
                try:
                    ts = pd.to_datetime(s, errors="raise")
                    return datetime.date(ts.year, ts.month, ts.day)
                except (ValueError, TypeError):
                    return None
    return None


def _month_bounds(month_col):
    mo = _MON_NUM[month_col.split("_")[0]]
    yr = int(month_col.split("_")[1])
    return datetime.date(yr, mo, 1), datetime.date(yr, mo, calendar.monthrange(yr, mo)[1])


def _week_end(d):
    """Sunday ending the Mon-Sun week containing d (weekday: Mon=0..Sun=6)."""
    return d + datetime.timedelta(days=(6 - d.weekday()))


def _workdays(a, b, holidays):
    """Mon-Fri, non-holiday dates in the inclusive range [a, b] -- matches the
    node WORKDAYS() helper exactly (weekday()<5 == Date.DayOfWeek(Day.Monday)<5)."""
    out = []
    d = a
    while d <= b:
        if d.weekday() < 5 and d not in holidays:
            out.append(d)
        d += datetime.timedelta(days=1)
    return out


def load_holidays(hol_path):
    """The hol_cal h_date set the node's WORKDAYS used (only h_date is consumed)."""
    wb = openpyxl.load_workbook(hol_path, data_only=True)
    try:
        for ws in wb.worksheets:
            hdr = [str(ws.cell(row=1, column=c).value) for c in range(1, ws.max_column + 1)]
            if "h_date" in hdr:
                ci = hdr.index("h_date") + 1
                hols = set()
                bad = []
                for r in range(2, ws.max_row + 1):
                    raw = ws.cell(row=r, column=ci).value
                    if _empty(raw):
                        continue
                    d = _as_date(raw)
                    if d is None:
                        bad.append((r, raw))
                    else:
                        hols.add(d)
                if bad:
                    raise ValueError(
                        f"{hol_path}: {len(bad)} h_date cell(s) not a parseable date "
                        f"(e.g. row {bad[0][0]} = {bad[0][1]!r}); the weekly spread "
                        f"must not run against a corrupt holiday calendar.")
                return hols
    finally:
        wb.close()
    raise KeyError(f"'h_date' column not found in {hol_path}")


def build_w_col_fcst(m_col, holidays):
    """Spread each non-zero person-month across its Sunday-ending weeks by
    working-day weight. FTE window = [Start,Term] clipped to the month; IC window
    = full month. Weights self-normalize within the window -> weekly ties to the
    monthly by construction. Returns a long DataFrame (W_DIMS)."""
    months = [c for c in m_col.columns if is_month(c)]
    rows = []
    stranded = []
    bad_dates = []
    for _, r in m_col.iterrows():
        pop = r["Pop"]
        raw_start, raw_term = r["Start_Date"], r["Term_Date"]
        start, term = _as_date(raw_start), _as_date(raw_term)
        # a present-but-unparseable date would silently skip the FTE clip -> halt
        if not _empty(raw_start) and start is None:
            bad_dates.append((r["EID"], "Start_Date", raw_start))
        if not _empty(raw_term) and term is None:
            bad_dates.append((r["EID"], "Term_Date", raw_term))
        dim_vals = {d: r[d] for d in DIM_CONTRACT}
        for col in months:
            val = r[col]
            if val is None or val == 0 or (isinstance(val, float) and val != val):
                continue
            ms, me = _month_bounds(col)
            if pop == "FTE":
                ws = max(start, ms) if start else ms
                we = min(term, me) if term else me
            else:  # IC -- full month, never clipped
                ws, we = ms, me
            wds = _workdays(ws, we, holidays)
            if not wds:
                stranded.append((pop, r["EID"], col, val))   # guard; expected to stay empty
                continue
            per_week = {}
            for d in wds:
                wk = _week_end(d)
                per_week[wk] = per_week.get(wk, 0) + 1
            total = len(wds)
            for wk, cnt in per_week.items():
                row = dict(dim_vals)
                row["Pop"] = pop
                row["Month"] = ms
                row["week_end"] = wk
                row["wk_cost"] = val * cnt / total
                rows.append(row)
    w = pd.DataFrame(rows, columns=W_DIMS)
    return w, dict(stranded=stranded, bad_dates=bad_dates, n_rows=len(w))


_NA = "\x00NA"


def _nkey(v):
    """NaN/None -> a stable sentinel so a blank dim can still be matched as a group
    key. np.nan != np.nan would otherwise make a tuple lookup miss and false-fail."""
    try:
        if pd.isna(v):
            return _NA
    except (TypeError, ValueError):
        pass
    return v


def validate_w_col_fcst(w, m_col):
    """Weekly wk_cost must sum to the monthly value at SOURCE-ROW grain -- the full
    dim tuple + Pop + Month, NaN-normalized and compared GROUP-TO-GROUP. Unlike a
    (Pop,EID,Asset,Month) per-row compare, this does not false-fail on a blank
    EID/Asset (NaN-normalized) or on a legitimate same-person multi-row split (the
    finer dims separate the rows; a true all-dims duplicate still ties group-to-group).
    The grain is the dim tuple, not a per-source-row id (none exists; none is needed)."""
    dims = DIM_CONTRACT + ["Pop"]
    months = [c for c in m_col.columns if is_month(c)]

    def _nz(v):
        return not (v is None or v == 0 or (isinstance(v, float) and v != v))

    # expected monthly, summed by (dims..., Month) with NaN-normalized keys
    exp = {}
    for _, r in m_col.iterrows():
        base = tuple(_nkey(r[d]) for d in dims)
        for col in months:
            val = r[col]
            if not _nz(val):
                continue
            ms, _ = _month_bounds(col)
            k = base + (ms,)
            exp[k] = exp.get(k, 0.0) + float(val)

    # actual weekly, summed by the SAME grain
    act = {}
    if len(w):
        wk = w.copy()
        for d in dims:
            wk[d] = wk[d].map(_nkey)
        grp = wk.groupby(dims + ["Month"], dropna=False)["wk_cost"].sum()
        for key, v in grp.items():
            act[tuple(key)] = float(v)

    eid_i, asset_i = dims.index("EID"), dims.index("Asset")
    fails = []
    worst = 0.0
    keys = set(exp) | set(act)
    for k in keys:
        e, a = exp.get(k, 0.0), act.get(k, 0.0)
        diff = abs(e - a)
        worst = max(worst, diff)
        if diff > 0.005 and len(fails) < 8:
            fails.append(f"grain EID {k[eid_i]}/{k[asset_i]} {k[-1]}: "
                         f"weekly {a:.4f} != monthly {e:.4f} (diff {diff:.4f})")
    return fails, dict(checked=len(keys), worst=worst)


# ======================================================================
# CoL.xlsx assembly -- FRESH-CREATE via fast_write (xlsxwriter), 6 sheets in order
# ======================================================================
COL_SHEET_ORDER = ["m_col_fcst", "w_col_fcst", "COL_ACTUALS", "COL_BP", "AVG_IC_COS", "CARL"]
COL_PASSTHRU = ["COL_ACTUALS", "COL_BP", "AVG_IC_COS", "CARL"]   # sheet name == node table name


def _read_table_rows(node_wb, table_name):
    for ws in node_wb.worksheets:
        if table_name in ws.tables:
            c1, r1, c2, r2 = range_boundaries(ws.tables[table_name].ref)
            return [[ws.cell(row=r, column=c).value for c in range(c1, c2 + 1)]
                    for r in range(r1, r2 + 1)]
    raise KeyError(f"table {table_name!r} not in node")


def _clean_cell(v):
    """pandas NA -> None (empty cell); pandas Timestamp -> python datetime; else as-is."""
    try:
        if pd.isna(v):
            return None
    except (TypeError, ValueError):
        pass
    if hasattr(v, "to_pydatetime"):
        return v.to_pydatetime()
    return v


def _df_rows(df):
    out = [list(df.columns)]
    for tup in df.itertuples(index=False, name=None):
        out.append([_clean_cell(v) for v in tup])
    return out


# The CoL.xlsx write streams through fast_write.write_workbook (xlsxwriter,
# constant-memory): native date serials, literal-'=' text, no O(n^2) per-row re-index.


def _tmp_sibling(dest_path):
    """A temp path in the SAME directory as dest (so os.replace is atomic on one
    filesystem). We validate the staged file, then promote -- never clobber-then-check."""
    d, b = os.path.split(dest_path)
    return os.path.join(d, f"_staging_{os.getpid()}_{b}")


def assemble_col_xlsx(node_path, dest_path, m_col, w_col):
    """Fresh-create CoL.xlsx: 2 derived DataFrames + 4 node passthroughs, in order.
    Streams via fast_write (xlsxwriter, constant-memory) -- native date serials and
    literal-'=' text, written in seconds."""
    sheets = [("m_col_fcst", _df_rows(m_col)), ("w_col_fcst", _df_rows(w_col))]
    node = openpyxl.load_workbook(node_path, data_only=True)
    try:
        for name in COL_PASSTHRU:
            sheets.append((name, _read_table_rows(node, name)))
    finally:
        node.close()
    os.makedirs(os.path.dirname(dest_path), exist_ok=True)
    fast_write.write_workbook(dest_path, sheets)


def validate_col_xlsx(dest_path, node_path, m_col, w_col):
    """Sheet order; derived sheets round-trip the in-memory DataFrames; the 4
    passthroughs tie cell-for-cell to their node tables. The staged sheet is BULK-read
    via iter_rows(values_only) (not per-cell ws.cell()), so a large round-trip takes
    seconds -- the identical _eq tie, without the slow per-cell access."""
    fails = []
    _ts = time.perf_counter()
    pub = openpyxl.load_workbook(dest_path, data_only=True)
    _d_staged = time.perf_counter() - _ts                      # timing: staged-file open+parse
    if pub.sheetnames != COL_SHEET_ORDER:
        fails.append(f"sheet order {pub.sheetnames} != {COL_SHEET_ORDER}")

    def _tie(name, src, clean, rc_word, diff_word):
        if name not in pub.sheetnames:
            fails.append(f"{name}: sheet missing")
            return
        pubrows = list(pub[name].iter_rows(values_only=True))   # one bulk read, fast
        if len(pubrows) != len(src):
            fails.append(f"{name}: {len(pubrows)} rows != {rc_word} {len(src)}")
            return
        width = len(src[0]) if src else 0
        diffs = 0
        for srow, prow in zip(src, pubrows):
            for j in range(width):
                sval = srow[j] if j < len(srow) else None
                pval = prow[j] if j < len(prow) else None
                if not _eq(clean(sval), pval):
                    diffs += 1
        if diffs:
            fails.append(f"{name}: {diffs} cells differ from {diff_word}")

    _ts = time.perf_counter()
    for name, df in [("m_col_fcst", m_col), ("w_col_fcst", w_col)]:
        _tie(name, _df_rows(df), _clean_cell, "expected", "the in-memory frame")
    _d_cmp_derived = time.perf_counter() - _ts                 # timing: derived _eq compare (CPU)
    _ts = time.perf_counter()
    node = openpyxl.load_workbook(node_path, data_only=True)
    _d_node = time.perf_counter() - _ts                        # timing: node open+parse
    _ts = time.perf_counter()
    try:
        for name in COL_PASSTHRU:
            _tie(name, _read_table_rows(node, name), lambda x: x, "node", "node table")
    finally:
        node.close()
    _d_cmp_pass = time.perf_counter() - _ts                    # timing: passthru read+compare
    pub.close()
    print(f"       [validate_col split] staged-read {_d_staged:6.2f}s | node-read {_d_node:6.2f}s | "
          f"compare-derived {_d_cmp_derived:6.2f}s | compare-passthru {_d_cmp_pass:6.2f}s", flush=True)
    return fails


def promote(tmp, dest):
    """Atomic promote AFTER a clean stage+validate -- never clobber-then-check."""
    os.replace(tmp, dest)


def run_selftest():
    """Threat-A frozen fixtures (in-memory, no I/O). Returns (ok, lines).
    GENUINELY ABSENT module -> WARN (a moved file cannot block the publish).
    PRESENT-but-broken (an orphaned import after a refactor, or a fixture that raises)
    -> HARD BLOCK (ok=False) so the placement guard can't be silently disabled on the
    one path that overwrites the live warehouse. A blanket `except ImportError` would
    swallow a 'cannot import name X' from a renamed symbol and falsely report 'not found'."""
    import importlib.util
    if importlib.util.find_spec("test_w_col_spread") is None:
        return True, ["WARN: test_w_col_spread not found; placement self-test SKIPPED."]
    try:
        import test_w_col_spread as _t
        return _t.run_fixtures()
    except Exception as e:
        return False, [f"SELF-TEST ERROR: test_w_col_spread present but failed "
                       f"({type(e).__name__}: {e}); refusing to publish."]


def stage_and_validate_col(node_path, dest_path, verbose=True):
    """Build m_col + w_col (with EVERY hard-halt: dim drift, stranded, bad dates,
    tie) -> fresh-create a STAGED temp sibling of dest_path -> validate the temp.
    Returns dict(ok, tmp, failures). Does NOT promote and does NOT run the fixture
    self-test (the caller runs that once). On any failure the temp is discarded and
    tmp is None. This is the step the top-level orchestrator stages in its two-phase
    commit. May raise (corrupt holiday file / missing node table) -- the caller traps."""
    def say(*a):
        if verbose:
            print(*a)
    _steps = []   # timing: (label, seconds) per internal step, printed at the end

    say("=" * 68)
    say("  BUILD m_col_fcst  (pandas unify of m_fte_fcst + m_ic_fcst)")
    say("=" * 68)
    _t = time.perf_counter()
    m_col, meta = build_m_col_fcst(node_path)
    _steps.append(("build_m_col_fcst  (opens node x2)", time.perf_counter() - _t))
    say(f"  FTE rows: {meta['n_fte']}   IC rows: {meta['n_ic']}   "
        f"-> m_col_fcst rows: {len(m_col)}")
    say(f"  month cols (dynamic): {len(meta['months'])} "
        f"({meta['months'][0]}..{meta['months'][-1]})")
    say(f"  total cols: {len(m_col.columns)}  "
        f"= {len(DIM_CONTRACT)} dims + Pop + {len(FTE_ONLY)} base/burden + {len(meta['months'])} months")
    if meta["issues"]:
        say("  SCHEMA DRIFT -- HALTING (no publish on a drifted/mixed schema):")
        for s in meta["issues"]:
            say(f"    - {s}")
        return dict(ok=False, tmp=None,
                    failures=["SCHEMA DRIFT: " + s for s in meta["issues"]])
    say(f"  Pop values: {sorted(m_col['Pop'].unique())}")
    say(f"  IC base/burden blank: "
        f"{m_col[m_col['Pop']=='IC'][FTE_ONLY].isna().all().all()}")
    say("-" * 68)
    say("  validation (each Pop slice ties to its source table):")
    _t = time.perf_counter()
    mfails = validate_m_col_fcst(m_col, node_path)
    _steps.append(("validate_m_col_fcst  (opens node x2)", time.perf_counter() - _t))
    if mfails:
        say("\n  FAIL:")
        for f in mfails:
            say(f"    - {f}")
        return dict(ok=False, tmp=None, failures=["m_col: " + f for f in mfails])
    say("  OK -- row counts dynamic, column order correct, both slices tie "
        "to source penny-for-penny, IC base/burden blank.")

    say("\n" + "=" * 68)
    say("  BUILD w_col_fcst  (weekly spread; FTE clip[Start,Term] / IC full-month)")
    say("=" * 68)
    _t = time.perf_counter()
    holidays = load_holidays(paths.HOLIDAY_CAL)
    w_col, wmeta = build_w_col_fcst(m_col, holidays)
    _steps.append(("load_holidays + build_w_col  (CPU spread)", time.perf_counter() - _t))
    say(f"  holidays loaded (hol_cal.h_date): {len(holidays)} dates")
    say(f"  w_col_fcst rows: {wmeta['n_rows']}   cols: {len(W_DIMS)} "
        f"(... {', '.join(W_DIMS[-4:])})")
    hard = []
    if wmeta["stranded"]:
        say(f"  !! STRANDED (empty workday window on a non-zero month): {len(wmeta['stranded'])}")
        for s in wmeta["stranded"][:5]:
            say(f"     {s}")
        hard += [f"STRANDED {s}" for s in wmeta["stranded"]]
    if wmeta["bad_dates"]:
        say(f"  !! UNPARSEABLE Start/Term dates (would skip the FTE clip): {len(wmeta['bad_dates'])}")
        for s in wmeta["bad_dates"][:5]:
            say(f"     {s}")
        hard += [f"BAD DATE {s}" for s in wmeta["bad_dates"]]
    _t = time.perf_counter()
    wfails, wstats = validate_w_col_fcst(w_col, m_col)
    _steps.append(("validate_w_col_fcst  (in-memory CPU)", time.perf_counter() - _t))
    say(f"  tie check: {wstats['checked']} grain keys, "
        f"worst abs diff ${wstats['worst']:.10f}")
    hard += wfails
    if hard:
        say("\n  FAIL:")
        for f in (wfails or hard):
            say(f"    - {f}")
        return dict(ok=False, tmp=None, failures=hard)
    say("  OK -- every person-month's weekly wk_cost sums to its monthly to the penny.")

    say("\n" + "=" * 68)
    say("  ASSEMBLE CoL.xlsx  (openpyxl fresh-create, 6 sheets in order)")
    say("=" * 68)
    tmp = _tmp_sibling(dest_path)
    say(f"  dest: {dest_path}")
    _t = time.perf_counter()
    assemble_col_xlsx(node_path, tmp, m_col, w_col)
    _steps.append(("assemble_col_xlsx  (opens node x1 + WRITE)", time.perf_counter() - _t))
    say(f"  staged -> {os.path.basename(tmp)}   sheets: {COL_SHEET_ORDER}")
    say("  validation (sheet order, derived round-trip, passthrough ties to node):")
    _t = time.perf_counter()
    cfails = validate_col_xlsx(tmp, node_path, m_col, w_col)
    _steps.append(("validate_col_xlsx  (reads staged x1 + node x1)", time.perf_counter() - _t))
    if cfails:
        try:
            os.remove(tmp)
        except OSError:
            pass
        say("\n  FAIL (staged file discarded; live CoL.xlsx untouched):")
        for f in cfails:
            say(f"    - {f}")
        return dict(ok=False, tmp=None, failures=cfails)
    say("  OK -- CoL.xlsx staged + validated; derived sheets round-trip, "
        "4 passthroughs tie to node.")
    say("  " + "-" * 60)
    say("  CoLF INTERNAL STEP TIMING (diagnostic -- which step ate the time):")
    for _lbl, _sec in _steps:
        say(f"     {_lbl:44} {_sec:8.2f}s")
    say("  (node is opened 6x total across CoL; Revenue/Pipeline open it 2x)")
    return dict(ok=True, tmp=tmp, failures=[])


def main():
    node = NODE_PATH["DN_HRIS_CoLF"]
    # Threat-A self-check first: frozen fixtures prove the weekly PLACEMENT logic and
    # the grain validator before touching data (no I/O, no real data -> no false-fail).
    print("=" * 68)
    print("  THREAT-A SELF-CHECK  (frozen placement + grain-validator fixtures)")
    print("=" * 68)
    ok, lines = run_selftest()
    for ln in lines:
        print(f"  {ln}")
    if not ok:
        print("  SELF-TEST FAILED -- placement/validator regression; refusing to publish.")
        return 1
    res = stage_and_validate_col(node, paths.PDW_COL, verbose=True)
    if not res["ok"]:
        return 1
    promote(res["tmp"], paths.PDW_COL)
    print("  OK -- CoL.xlsx validated then promoted; derived sheets round-trip, "
          "4 passthroughs tie to node.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
