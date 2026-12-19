r"""
PDW publisher (Phase 2) -- FRESH-CREATE from refreshed super-node tables (xlsxwriter
write via fast_write, openpyxl read-back to validate).

Pattern: never open the existing PDW target; build a brand-new
workbook from the node's tables and overwrite. Fresh-create ties to the penny and
has no corruption surface (corruption only ever comes from load_workbook(existing)
-> save() on a feature-rich file; the PDW is a plain-values store).

PASSTHROUGH nodes (AB_REV, PLMD): each PDW sheet is one node table, written as
plain values (header row + data) in the crosswalked sheet name + order. The
production PDW files carry NO Excel Tables, so we write
plain ranges -- what the model's Power Query and the monthly reporting read.

CoLF is DERIVED (m_col_fcst + w_col_fcst from pandas) and is built in
publish_col.py; its passthrough sheets (COL_ACTUALS/COL_BP/AVG_IC_COS/CARL)
reuse the same mechanics.

Usage:
    py publish.py REVENUE     # fresh-create + validate Revenue.xlsx
    py publish.py PIPELINE    # fresh-create + validate Pipeline.xlsx

Each PDW sheet map entry: (pdw_sheet_name, node_table_name).
"""

import os
import sys
import math
import datetime
import openpyxl
from openpyxl.utils import range_boundaries


def _cell_eq(a, b):
    """Tie test for a round-tripped cell. Absorbs two benign round-trip artifacts:
    (1) float last-ULP serialization noise (Excel XML vs the written file) -- compared
        with a tight tolerance, which still catches any material (>sub-penny) change;
    (2) empty string '' written as an empty cell reads back as None -- both 'empty'."""
    if (a is None or a == "") and (b is None or b == ""):
        return True
    if isinstance(a, bool) or isinstance(b, bool):
        return a == b
    if isinstance(a, (int, float)) and isinstance(b, (int, float)):
        return math.isclose(a, b, rel_tol=1e-9, abs_tol=1e-6)
    # native date (publisher writes) vs datetime-at-midnight (node stores) for
    # the same calendar day tie -- a native date must not trip the round-trip gate.
    if isinstance(a, datetime.date) and isinstance(b, datetime.date):
        return (a.year, a.month, a.day) == (b.year, b.month, b.day)
    return a == b

THIS_DIR = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, THIS_DIR)
import paths
import fast_write

# node label -> node .xlsx path (from the single source of truth in paths.py)
NODE_PATH = {label: path for (label, path, _s, _c) in paths.SUPER_NODES}

# ----- crosswalked sheet maps: (pdw_sheet_name, node_table_name), in PDW order -----
REVENUE_MAP = [
    ("m_rev_fcst",  "m_rev_fcst"),
    ("w_rev_fcst",  "w_rev_fcst"),
    ("GL Actuals",  "GL_Actuals"),   # table is GL_Actuals (underscore) -> sheet "GL Actuals"
    ("ARBM",        "ARBM"),
    ("ARBA",        "ARBA"),
    ("MARBA",       "MARBA"),
    ("RBP",         "RBP"),
]

PIPELINE_MAP = [
    ("Pipeline_Overview",  "Pipeline_Overview"),
    ("Qualified_Pipeline", "Qualified_Pipeline"),
    ("m_backlog_fcst",     "m_backlog_fcst"),
    ("w_backlog_fcst",     "w_backlog_fcst"),
]

JOBS = {
    "REVENUE":  ("DN_NS_AB_REV", paths.PDW_REVENUE,  REVENUE_MAP),
    "PIPELINE": ("DN_HS_PLMD",   paths.PDW_PIPELINE, PIPELINE_MAP),
    # "COL": derived -- built separately
}


def _read_table(node_wb, table_name):
    """Rows (incl. header as rows[0]) of a node table, as CACHED values."""
    for ws in node_wb.worksheets:
        if table_name in ws.tables:
            c1, r1, c2, r2 = range_boundaries(ws.tables[table_name].ref)
            return [[ws.cell(row=r, column=c).value for c in range(c1, c2 + 1)]
                    for r in range(r1, r2 + 1)]
    raise KeyError(f"table {table_name!r} not found in {node_wb}")


# The write streams through fast_write.write_workbook (xlsxwriter, constant-
# memory): native date serials, literal-'=' text, no O(n^2) per-row re-index.


def _tmp_sibling(dest_path):
    """A temp path in the SAME directory as dest (atomic os.replace on one FS).
    We validate the staged file, then promote -- never clobber-then-check."""
    d, b = os.path.split(dest_path)
    return os.path.join(d, f"_staging_{os.getpid()}_{b}")


def fresh_create(node_path, dest_path, sheet_map):
    """Build a NEW workbook from the node's tables via fast_write (xlsxwriter,
    constant-memory) -- native date serials and literal-'=' text, with no O(n^2)
    per-row re-index. Returns the per-sheet counts."""
    # NOT read_only: openpyxl ReadOnlyWorksheet has no .tables; data_only gives
    # the cached (post-refresh) values we want.
    node = openpyxl.load_workbook(node_path, data_only=True)
    try:
        sheets = [(pdw_sheet, _read_table(node, table_name))
                  for pdw_sheet, table_name in sheet_map]
    finally:
        node.close()
    os.makedirs(os.path.dirname(dest_path), exist_ok=True)
    return fast_write.write_workbook(dest_path, sheets)


def validate(node_path, dest_path, sheet_map):
    """Cell-for-cell round-trip: every published sheet must equal its node table.
    Returns a list of failure strings (empty = penny-for-penny tie)."""
    node = openpyxl.load_workbook(node_path, data_only=True)
    pub = openpyxl.load_workbook(dest_path, data_only=True)
    failures = []
    want_order = [s for s, _ in sheet_map]
    if pub.sheetnames != want_order:
        failures.append(f"sheet order {pub.sheetnames} != expected {want_order}")
    for pdw_sheet, table_name in sheet_map:
        src = _read_table(node, table_name)
        ws = pub[pdw_sheet]
        ncol = len(src[0]) if src else 0
        pubrows = [[ws.cell(row=r, column=c).value for c in range(1, ncol + 1)]
                   for r in range(1, len(src) + 1)]
        if len(pubrows) != len(src):
            failures.append(f"{pdw_sheet}: {len(pubrows)} rows != node {len(src)}")
            continue
        diffs = []
        for i, (a, b) in enumerate(zip(src, pubrows)):
            badcols = [j for j, (x, y) in enumerate(zip(a, b)) if not _cell_eq(x, y)]
            if badcols:
                diffs.append((i, badcols))
        if diffs:
            i0, c0 = diffs[0]
            failures.append(f"{pdw_sheet}: {len(diffs)} row(s) differ materially "
                            f"(first row {i0}, cols {c0})")
        else:
            print(f"  OK  {pdw_sheet:20} {len(src)-1:>6} data rows x {ncol} cols  TIES")
    node.close(); pub.close()
    return failures


def promote(tmp, dest):
    """Atomic promote AFTER a clean stage+validate -- never clobber-then-check."""
    os.replace(tmp, dest)


def stage_and_validate(job_key, verbose=True):
    """Fresh-create + validate to a STAGED temp sibling of the dest. Does NOT promote.
    Returns dict(ok, tmp, dest, label, failures, counts); on failure the temp is
    discarded and tmp is None. This is the step the top-level orchestrator calls for
    its two-phase (stage-all -> promote-all) commit."""
    def say(*a):
        if verbose:
            print(*a)
    if job_key not in JOBS:
        return dict(ok=False, tmp=None, dest=None, label=job_key, counts={},
                    failures=[f"unknown job {job_key!r}; choose from {list(JOBS)}"])
    label, dest, sheet_map = JOBS[job_key]
    node_path = NODE_PATH[label]
    say("=" * 68)
    say(f"  PUBLISH {job_key}: {label} -> {os.path.basename(dest)}")
    say("=" * 68)
    say(f"  node: {node_path}")
    say(f"  dest: {dest}")
    say("-" * 68)
    tmp = _tmp_sibling(dest)
    counts = fresh_create(node_path, tmp, sheet_map)
    say("  staged sheets (rows incl header x cols):")
    for s, (r, c) in counts.items():
        say(f"     {s:20} {r:>6} x {c}")
    say("-" * 68)
    say("  round-trip validation (staged == node table):")
    failures = validate(node_path, tmp, sheet_map)
    if failures:
        try:
            os.remove(tmp)
        except OSError:
            pass
        say("\n  FAIL (staged file discarded; live target untouched):")
        for f in failures:
            say(f"    - {f}")
        return dict(ok=False, tmp=None, dest=dest, label=label, counts=counts,
                    failures=failures)
    return dict(ok=True, tmp=tmp, dest=dest, label=label, counts=counts, failures=[])


def main(job_key):
    res = stage_and_validate(job_key, verbose=True)
    if res["dest"] is None:            # unknown job
        print(res["failures"][0])
        return 2
    if not res["ok"]:
        return 1
    promote(res["tmp"], res["dest"])
    print(f"\n  PASS: {os.path.basename(res['dest'])} validated then promoted; "
          f"ties to the node penny-for-penny.")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1] if len(sys.argv) > 1 else "REVENUE"))
