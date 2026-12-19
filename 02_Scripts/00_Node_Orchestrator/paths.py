r"""
Path + node constants for the Super-Node Refresh + Cerberus publisher.

LIVE CONFIG: points at the FP&A tree. Super nodes live in
02_Cerebro\02_Nodes; the PDW warehouse is 02_Cerebro\01_PDW. This orchestrator
code lives beside the shared COM lib in
03_Cerberus\02_Scripts\00_Node_Orchestrator; lib/ is shared with the Model
Orchestrator.

Flat module (NOT a `config/` package) on purpose: the Model Orchestrator puts
this directory on sys.path for `lib`, and a package named `config` would be a
second namespace to collide with. Every caller passes ATTACH_ANCHOR to
open_excel() explicitly.
"""
import os
import tempfile

# --- FP&A roots (02_Cerebro) ---
NODES_ROOT = r"C:\FPA\02_Cerebro\02_Nodes"
PDW_ROOT   = r"C:\FPA\02_Cerebro\01_PDW"

# --- The three super nodes: (label, path, gate_sheet, gate_cell) ---
# Gate cell = the node's own checksum, 1=pass / 0=fail (the only 0/1 cell on each
# Controls sheet).
SUPER_NODES = [
    ("DN_NS_AB_REV", rf"{NODES_ROOT}\DN_NS_AB_REV.xlsx", "Controls", "D8"),
    ("DN_HS_PLMD",   rf"{NODES_ROOT}\DN_HS_PLMD.xlsx",   "Controls", "E22"),
    ("DN_HRIS_CoLF", rf"{NODES_ROOT}\DN_HRIS_CoLF.xlsx", "Controls", "D21"),
]

# --- Expected tables per node (post-run presence check; anti-silent-save) ---
EXPECTED_TABLES = {
    "DN_NS_AB_REV": ["m_rev_fcst", "w_rev_fcst", "GL_Actuals"],
    "DN_HS_PLMD":   ["m_backlog_fcst", "w_backlog_fcst", "Pipeline_Overview"],
    "DN_HRIS_CoLF": ["m_fte_fcst", "m_ic_fcst", "COL_ACTUALS", "COL_BP", "AVG_IC_COS"],
}

# --- PDW publish destinations (live warehouse) ---
PDW_REVENUE  = rf"{PDW_ROOT}\Financials\Forecasting\Revenue\Revenue.xlsx"
PDW_PIPELINE = rf"{PDW_ROOT}\Pipeline\Pipeline.xlsx"
PDW_COL      = rf"{PDW_ROOT}\Financials\Forecasting\Cost of Labor\CoL.xlsx"
# Holiday calendar the node's WORKDAYS used (hol_cal.h_date) -- the weekly spread
# MUST read this same list to reconcile to the monthly.
HOLIDAY_CAL  = rf"{PDW_ROOT}\Ancillary\Holiday_Calendar.xlsx"

# --- Excel acquisition anchor ---
# Per-user OS temp dir: exists on every Windows box, always writable, no admin,
# local (never OneDrive/SharePoint), auto-cleaned, and regenerated on demand by
# the lib if missing. No drive letter, no env var, no setup on a new machine.
ATTACH_ANCHOR = os.path.join(tempfile.gettempdir(), "_excel_attach_anchor.xlsx")
