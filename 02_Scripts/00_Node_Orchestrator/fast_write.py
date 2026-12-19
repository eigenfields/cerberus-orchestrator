r"""
fast_write.py -- the fast PDW sheet writer (xlsxwriter, constant-memory).

WHY THIS EXISTS: appending each row with openpyxl and then re-indexing
`ws[ws.max_row]` to normalize every cell is O(n^2) as the sheet grows, so a
large weekly sheet takes minutes to write. xlsxwriter in constant_memory mode
streams rows forward with no re-index, so the same write is single-digit seconds.

CELL SEMANTICS (so the round-trip validators tie and Power Query reads stable
types):
  - datetime / date  -> a NATIVE Excel date serial (time dropped) with the
    'm/d/yyyy' number format, so Excel stores a true Date and PQ reads `type date`.
  - a leading-'=' string -> LITERAL text (write_string), never a formula.
  - None / '' / NaN / NaT -> a blank cell (reads back as None; the validators
    treat None and '' as equal).
  - bool before int (bool is an int subclass), so TRUE/FALSE are not written as 1/0.

The caller passes already-cleaned Python values for derived (pandas) frames
(pd.NA -> None, Timestamp -> datetime via the caller's _clean_cell); passthrough
rows come straight from openpyxl as native types. The defensive NaN/NaT/Timestamp
handling here is belt-and-suspenders so a stray pandas value can never mis-type.
"""

import datetime
import xlsxwriter

DATE_FMT = "m/d/yyyy"


def _write_cell(ws, r, c, v, dfmt):
    if v is None:
        ws.write_blank(r, c, None); return
    if isinstance(v, bool):                      # before int: bool is an int subclass
        ws.write_boolean(r, c, v); return
    if isinstance(v, float) and v != v:          # NaN (never == itself)
        ws.write_blank(r, c, None); return
    if isinstance(v, datetime.datetime):
        ws.write_datetime(r, c, v.date(), dfmt); return   # drop time -> whole-day serial
    if isinstance(v, datetime.date):
        ws.write_datetime(r, c, v, dfmt); return
    if isinstance(v, (int, float)):
        ws.write_number(r, c, v); return
    if isinstance(v, str):
        if v == "":
            ws.write_blank(r, c, None); return
        ws.write_string(r, c, v); return         # literal; a leading '=' stays text
    # pandas Timestamp / NaT or any other date-like object
    if hasattr(v, "to_pydatetime"):
        try:
            if v != v:                           # NaT compares unequal to itself
                ws.write_blank(r, c, None); return
        except (TypeError, ValueError):
            pass
        d = v.to_pydatetime()
        ws.write_datetime(r, c, d.date(), dfmt); return
    ws.write_string(r, c, str(v))                # last-resort: never let write() guess a formula


def write_workbook(dest_path, sheets):
    """sheets: list of (sheet_name, rows); rows[0] is the header, each row a list of
    values. Streams every sheet to dest_path with xlsxwriter (constant_memory). Returns
    a {sheet: (n_rows_incl_header, n_cols)} count dict for the caller's log/validation."""
    counts = {}
    wb = xlsxwriter.Workbook(dest_path, {"constant_memory": True, "in_memory": False})
    dfmt = wb.add_format({"num_format": DATE_FMT})
    try:
        for name, rows in sheets:
            ws = wb.add_worksheet(name)
            for r, row in enumerate(rows):
                for c, v in enumerate(row):
                    _write_cell(ws, r, c, v, dfmt)
            counts[name] = (len(rows), len(rows[0]) if rows else 0)
    finally:
        wb.close()
    return counts
