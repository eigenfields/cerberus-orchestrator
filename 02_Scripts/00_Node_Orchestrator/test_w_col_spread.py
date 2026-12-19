r"""
Threat-A regression guard for the CoLF weekly spread (publish_col.build_w_col_fcst)
and the grain-aware tie validator (publish_col.validate_w_col_fcst).

"Threat A" names the weekly-spread placement blind spot: a sum-tie cannot see a
wrong week.

WHY THIS EXISTS
  wk_cost = val * cnt / total self-normalizes, so each person-month's weekly rows
  sum to the monthly value for ANY window / holiday set / week mapping. The runtime
  tie-check is therefore STRUCTURALLY BLIND to a wrong PLACEMENT (which weeks get the
  money). A future code regression -- clipping IC to [Start,Term] (the documented
  footgun), dropping the FTE clamp-to-month, mis-mapping _week_end, ignoring holidays,
  forgetting leap day -- would misplace cost while the sum stays green and ship
  silently. This test freezes the CORRECT per-week placement as hand-pinned literals
  (independently derived from raw-calendar arithmetic, NOT by calling the code under
  test) so any such regression fails loudly at dev time and at publisher startup.

WHAT IT GUARDS
  - 8 placement fixtures (exact per-week rows, float-tolerant set, + sum tie):
      A continuing FTE (prior Start + future Term)  -> clamp-to-month both directions
      B FTE mid-month hire                          -> start-clip (no pre-hire weeks)
      C FTE mid-month term                          -> end-clip  (no post-term weeks)
      D1 IC bills BEFORE its Start                  -> IC never clipped (strand trap)
      D2 IC mid-month Start AND Term                -> IC never clipped (both sides)
      E straddle Dec->Jan                           -> Month=ms stamp + year rollover
      F holiday week (multi-week)                   -> holiday lowers the weight
      G leap Feb-2028                               -> _month_bounds leap/month-end
    Calendar coverage: 30-day (Nov), 31-day-ending-weekday (Dec 31 = Thu), leap Feb-29.
  - validator sub-test: POSITIVE (legit same-(EID,Asset) multi-row split passes),
    NEGATIVE (a broken tie is caught -> proves the validator still has teeth),
    NaN-key (a blank Asset reconciles, not a false-fail).

Run standalone:  py test_w_col_spread.py   (includes the write-path round-trip)
Also called by publish_col.main() at startup via run_fixtures() (in-memory, no I/O).
"""
import os
import sys
import math
import datetime
from datetime import date as D

THIS_DIR = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, THIS_DIR)
import pandas as pd
import openpyxl
from publish_col import (build_w_col_fcst, validate_w_col_fcst,
                         DIM_CONTRACT, FTE_ONLY, W_DIMS, _df_rows)


def make_mcol(people, month_cols):
    """Build a synthetic m_col DataFrame (real column contract) from tiny specs.
    person: {pop, eid?, asset?, start, term, dims?:{...}, '<Mon_YYYY>': val, ...}."""
    rows = []
    for i, p in enumerate(people):
        r = {d: "x" for d in DIM_CONTRACT}
        r["EID"] = p.get("eid", i + 1)
        r["Asset"] = p.get("asset", "A" + str(p.get("eid", i + 1)))
        r["Start_Date"] = p.get("start")
        r["Term_Date"] = p.get("term")
        r["Pop"] = p["pop"]
        r["Mthly_Base"] = None
        r["Mthly_Burden"] = None
        for mc in month_cols:
            r[mc] = p.get(mc, 0)
        for k, v in p.get("dims", {}).items():
            r[k] = v
        rows.append(r)
    return pd.DataFrame(rows, columns=DIM_CONTRACT + ["Pop"] + FTE_ONLY + month_cols)


def _rows_of(w):
    return [(r.Month, r.week_end, float(r.wk_cost)) for r in w.itertuples(index=False)]


def _cmp(expected, actual):
    """Bijection, exact on the two dates, float-tolerant on wk_cost. Returns an
    error string or None. Missing AND spurious rows both fail (set equality)."""
    e, a = sorted(expected), sorted(actual)
    if len(e) != len(a):
        return f"row count {len(a)} != expected {len(e)}"
    for (em, ewk, ec), (am, awk, ac) in zip(e, a):
        if em != am or ewk != awk:
            return f"key {(am, awk)} != expected {(em, ewk)}"
        if not math.isclose(ec, ac, rel_tol=1e-9, abs_tol=1e-6):
            return f"{(am, awk)} wk_cost {ac} != expected {ec}"
    return None


# ----------------------------------------------------------------------
# Golden placement fixtures. Expected rows are hand-pinned literals derived
# from raw-calendar arithmetic (see header). DO NOT regenerate these by calling
# build_w_col_fcst -- that would make the guard circular. The workday counts
# behind each literal are in the comment so a reader can verify off a calendar.
# ----------------------------------------------------------------------
PLACEMENT = [
    dict(label="A continuing-FTE Dec2026 (prior Start + future Term; clamp-to-month)",
         people=[dict(pop="FTE", start=D(2026, 6, 15), term=D(2027, 6, 30))],
         months=["Dec_2026"], val=99990.0, hols=set(),
         # Dec-2026 workdays by week_end: 4,5,5,5,4 (total 23); clamped to Dec only
         golden=[(D(2026, 12, 1), D(2026, 12, 6), 17389.565217),
                 (D(2026, 12, 1), D(2026, 12, 13), 21736.956522),
                 (D(2026, 12, 1), D(2026, 12, 20), 21736.956522),
                 (D(2026, 12, 1), D(2026, 12, 27), 21736.956522),
                 (D(2026, 12, 1), D(2027, 1, 3), 17389.565217)]),
    dict(label="B FTE mid-month HIRE Nov2026 (Start Nov16; no pre-hire weeks)",
         people=[dict(pop="FTE", start=D(2026, 11, 16), term=None)],
         months=["Nov_2026"], val=50000.0, hols=set(),
         # workdays 5,5,1 (total 11); week ending Nov15 absent
         golden=[(D(2026, 11, 1), D(2026, 11, 22), 22727.272727),
                 (D(2026, 11, 1), D(2026, 11, 29), 22727.272727),
                 (D(2026, 11, 1), D(2026, 12, 6), 4545.454545)]),
    dict(label="C FTE mid-month TERM Aug2027 (Term Aug13; no post-term weeks)",
         people=[dict(pop="FTE", start=None, term=D(2027, 8, 13))],
         months=["Aug_2027"], val=50000.0, hols=set(),
         # workdays 5,5 (total 10); weeks after Aug13 absent
         golden=[(D(2027, 8, 1), D(2027, 8, 8), 25000.0),
                 (D(2027, 8, 1), D(2027, 8, 15), 25000.0)]),
    dict(label="D1 IC bills BEFORE Start Jan2027 (Start Feb10; IC never clipped)",
         people=[dict(pop="IC", start=D(2027, 2, 10), term=None)],
         months=["Jan_2027"], val=30000.0, hols=set(),
         # full Jan: 1,5,5,5,5 (total 21); a clip here would strand the row
         golden=[(D(2027, 1, 1), D(2027, 1, 3), 1428.571429),
                 (D(2027, 1, 1), D(2027, 1, 10), 7142.857143),
                 (D(2027, 1, 1), D(2027, 1, 17), 7142.857143),
                 (D(2027, 1, 1), D(2027, 1, 24), 7142.857143),
                 (D(2027, 1, 1), D(2027, 1, 31), 7142.857143)]),
    dict(label="D2 IC mid-month Start AND Term Oct2027 (IC never clipped, both sides)",
         people=[dict(pop="IC", start=D(2027, 10, 8), term=D(2027, 10, 20))],
         months=["Oct_2027"], val=40000.0, hols=set(),
         # full Oct: 1,5,5,5,5 (total 21); clip either side would drop weeks
         golden=[(D(2027, 10, 1), D(2027, 10, 3), 1904.761905),
                 (D(2027, 10, 1), D(2027, 10, 10), 9523.809524),
                 (D(2027, 10, 1), D(2027, 10, 17), 9523.809524),
                 (D(2027, 10, 1), D(2027, 10, 24), 9523.809524),
                 (D(2027, 10, 1), D(2027, 10, 31), 9523.809524)]),
    dict(label="E straddle Dec2027->Jan2028 (Month=ms stamp + year rollover)",
         people=[dict(pop="FTE", start=None, term=None)],
         months=["Dec_2027"], val=62000.0, hols=set(),
         # workdays 3,5,5,5,5 (total 23); last week_end is in Jan-2028, Month stays Dec
         golden=[(D(2027, 12, 1), D(2027, 12, 5), 8086.956522),
                 (D(2027, 12, 1), D(2027, 12, 12), 13478.26087),
                 (D(2027, 12, 1), D(2027, 12, 19), 13478.26087),
                 (D(2027, 12, 1), D(2027, 12, 26), 13478.26087),
                 (D(2027, 12, 1), D(2028, 1, 2), 13478.26087)]),
    dict(label="F holiday week Mar2027 (Wed Mar3 holiday lowers week weight)",
         people=[dict(pop="FTE", start=D(2027, 3, 1), term=D(2027, 3, 12))],
         months=["Mar_2027"], val=9000.0, hols={D(2027, 3, 3)},
         # week1 4 workdays (Mar3 holiday), week2 5 (total 9) -> 4000 < 5000
         golden=[(D(2027, 3, 1), D(2027, 3, 7), 4000.0),
                 (D(2027, 3, 1), D(2027, 3, 14), 5000.0)]),
    dict(label="G leap Feb-2028 IC (Feb29 Tue placed; month-end bleed to Mar5)",
         people=[dict(pop="IC", start=None, term=None)],
         months=["Feb_2028"], val=42000.0, hols=set(),
         # workdays 4,5,5,5,2 (total 21); the trailing 2 incl Feb29 -> bleeds to Mar5
         golden=[(D(2028, 2, 1), D(2028, 2, 6), 8000.0),
                 (D(2028, 2, 1), D(2028, 2, 13), 10000.0),
                 (D(2028, 2, 1), D(2028, 2, 20), 10000.0),
                 (D(2028, 2, 1), D(2028, 2, 27), 10000.0),
                 (D(2028, 2, 1), D(2028, 3, 5), 4000.0)]),
]


def run_placement():
    """In-memory placement fixtures. Returns list of (label, ok, detail)."""
    out = []
    for c in PLACEMENT:
        person = dict(c["people"][0])
        person[c["months"][0]] = c["val"]
        df = make_mcol([person], c["months"])
        w, meta = build_w_col_fcst(df, c["hols"])
        if meta["stranded"]:
            out.append((c["label"], False, f"STRANDED {meta['stranded']}")); continue
        if meta.get("bad_dates"):
            out.append((c["label"], False, f"bad_dates {meta['bad_dates']}")); continue
        err = _cmp(c["golden"], _rows_of(w))
        if err:
            out.append((c["label"], False, err)); continue
        s = sum(x[2] for x in _rows_of(w))
        if not math.isclose(s, c["val"], abs_tol=0.005):
            out.append((c["label"], False, f"sum {s} != val {c['val']}")); continue
        # F: explicit holiday-week-is-lighter check (belt on the golden)
        if c["label"].startswith("F"):
            rows = {wk: cc for _, wk, cc in _rows_of(w)}
            if not rows[D(2027, 3, 7)] < rows[D(2027, 3, 14)]:
                out.append((c["label"], False, "holiday week not lighter")); continue
        out.append((c["label"], True, "exact rows + sum tie"))
    return out


def run_validator():
    """Grain-aware validator sub-test: positive, negative (teeth), NaN-key.
    Returns list of (label, ok, detail)."""
    out = []
    # POSITIVE: same (EID,Asset) split across a finer dim (Pay Scale), diff values,
    # same month. A (Pop,EID,Asset,Month) grain would pool them -> false-fail; the
    # full-dim-tuple grain separates -> must PASS.
    people = [
        dict(pop="FTE", eid=500, asset="A500", start=None, term=None,
             dims={"Pay Scale": "S1"}, **{"Jun_2027": 10000.0}),
        dict(pop="FTE", eid=500, asset="A500", start=None, term=None,
             dims={"Pay Scale": "S2"}, **{"Jun_2027": 6000.0}),
    ]
    mcol = make_mcol(people, ["Jun_2027"])
    w, meta = build_w_col_fcst(mcol, set())
    fails, _ = validate_w_col_fcst(w, mcol)
    out.append(("validator POSITIVE (same-EID finer-dim split reconciles)",
                not fails, "no false-fail" if not fails else f"false-fail: {fails}"))

    # NEGATIVE: corrupt one weekly row's wk_cost -> validator MUST return a fail.
    w_bad = w.copy()
    w_bad.iloc[0, w_bad.columns.get_loc("wk_cost")] *= 1.5
    fails_bad, _ = validate_w_col_fcst(w_bad, mcol)
    out.append(("validator NEGATIVE (broken tie is caught -> still has teeth)",
                bool(fails_bad), f"caught: {fails_bad[:1]}" if fails_bad else "MISS: no fail on a broken tie"))

    # NaN-KEY: a blank Asset must reconcile (NaN-normalized), not false-fail.
    pn = [dict(pop="IC", eid=700, asset=None, start=None, term=None, **{"Jul_2027": 5000.0})]
    mcn = make_mcol(pn, ["Jul_2027"])
    wn, _ = build_w_col_fcst(mcn, set())
    fails_n, _ = validate_w_col_fcst(wn, mcn)
    out.append(("validator NaN-KEY (blank Asset reconciles, no false-fail)",
                not fails_n, "no false-fail" if not fails_n else f"false-fail: {fails_n}"))
    return out


def run_fixtures():
    """In-memory guard for publisher startup (no file I/O). Returns (ok, lines)."""
    place = run_placement()
    val = run_validator()
    lines = []
    pp = sum(1 for _, ok, _ in place if ok)
    vp = sum(1 for _, ok, _ in val if ok)
    lines.append(f"self-test: placement {pp}/{len(place)} PASS, validator {vp}/{len(val)} PASS")
    for label, ok, detail in place + val:
        if not ok:
            lines.append(f"  FAIL  {label}: {detail}")
    return (pp == len(place) and vp == len(val)), lines


def run_writepath_roundtrip():
    """Write one placement case's weekly through the publisher's row conversion
    (_df_rows -> openpyxl), read it back, and assert (Month, week_end, wk_cost) against the SAME
    golden literals -- directly, NOT through _clean_cell. Catches a _df_rows/_clean_cell
    corruption (e.g. round-to-cents) that validate_col_xlsx cannot (it is self-
    referential). Returns (label, ok, detail)."""
    c = PLACEMENT[0]  # Case A
    person = dict(c["people"][0]); person[c["months"][0]] = c["val"]
    df = make_mcol([person], c["months"])
    w, _ = build_w_col_fcst(df, c["hols"])
    tmp = os.path.join(THIS_DIR, f"_wpath_{os.getpid()}.xlsx")
    try:
        wb = openpyxl.Workbook(); wb.remove(wb.active)
        ws = wb.create_sheet("w_col_fcst")
        for row in _df_rows(w):
            ws.append(row)
        wb.save(tmp); wb.close()
        pb = openpyxl.load_workbook(tmp, data_only=True)
        ws = pb["w_col_fcst"]
        hdr = [cell.value for cell in ws[1]]
        mi, wi, ci = hdr.index("Month"), hdr.index("week_end"), hdr.index("wk_cost")
        act = []
        for r in range(2, ws.max_row + 1):
            m = ws.cell(r, mi + 1).value
            wk = ws.cell(r, wi + 1).value
            cc = ws.cell(r, ci + 1).value
            act.append((_to_date(m), _to_date(wk), float(cc)))
        pb.close()
    finally:
        if os.path.exists(tmp):
            os.remove(tmp)
    err = _cmp(c["golden"], act)
    return ("write-path round-trip (CaseA through _df_rows -> .xlsx -> read back)",
            err is None, err or "disk rows match golden literals")


def _to_date(v):
    if isinstance(v, datetime.datetime):
        return v.date()
    return v


def main():
    print("=" * 74)
    print("  THREAT-A FIXTURE TEST  (weekly placement + grain validator + write path)")
    print("=" * 74)
    place = run_placement()
    val = run_validator()
    wp = run_writepath_roundtrip()
    allrows = place + val + [wp]
    for label, ok, detail in allrows:
        print(f"  [{'PASS' if ok else 'FAIL'}]  {label}")
        if not ok:
            print(f"           -> {detail}")
    npass = sum(1 for _, ok, _ in allrows if ok)
    print("-" * 74)
    print(f"  {npass}/{len(allrows)} checks passed "
          f"({len(place)} placement, {len(val)} validator, 1 write-path)")
    return 0 if npass == len(allrows) else 1


if __name__ == "__main__":
    sys.exit(main())
