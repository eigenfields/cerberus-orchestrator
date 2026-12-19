"""
Central path constants for the Model Orchestrator.

All model + source-dependency paths live here so run_model_chain.py stays clean
and a maintainer only has to edit this one file to repoint anything.

NOTE this module is FLAT (paths.py at the package root, the same as the Node
Orchestrator's): run_model_chain.py puts BOTH orchestrator directories on
sys.path (its own for this module, 00_Node_Orchestrator's for lib/excel_com.py),
and a `config` package in either would collide at import time. Flat module = no
namespace collision, same one-file-repoint deal.
"""

import os
import tempfile

MODELS_ROOT = r"C:\FPA\01_Models\01_Reports"
SOURCE_ROOT = r"C:\FPA\02_Cerebro\03_Source"
PDW_ROOT = r"C:\FPA\02_Cerebro\01_PDW"

# The two model workbooks, in REFRESH ORDER. Order is load-bearing for position 1:
# the Roll-Up's "Horizon" query Get-Datas FROM Revenue_Forecast.xlsm, so the model
# must be refreshed, calculated and SAVED before the Roll-Up refreshes.
REVENUE_FORECAST = rf"{MODELS_ROOT}\01_Forecasting\Revenue_Forecast.xlsm"
HLV_CIS_ROLLUP = rf"{MODELS_ROOT}\03_Financials\HLV_CIS_Roll-Up.xlsx"

MODEL_CHAIN = [
    ("Revenue_Forecast", REVENUE_FORECAST),
    ("HLV_CIS_Roll-Up", HLV_CIS_ROLLUP),
]

# Sheets that must exist in each workbook after a refresh (validation is
# openpyxl read-only, post-save). Presence + the Horizon coherence check below;
# deep number-proving belongs to the downstream reporting's own validation, not the refresh
# mechanics. The Roll-Up's layout is fixed, so all 7 of its sheets are pinned.
REQUIRED_SHEETS = {
    "Revenue_Forecast": ["I&D", "Forecast (HLV)", "Dashboard", "PLC"],
    "HLV_CIS_Roll-Up": ["Params", "HLV", "Consulting", "Engineering",
                        "Managed Services", "SG&A", "GL_Data"],
}

# The Horizon GL_LMC cell, PER FILE (its location differs by workbook):
# Revenue_Forecast computes it as =MAX(GL_Actuals[Period]) at I&D!C7; the Roll-Up
# queries Horizon from the model and lands GL_LMC at Params!C6. Post-run coherence:
# both cached values must be EQUAL datetimes, so a mis-ordered or failed refresh
# fails HERE, not later in the downstream reporting.
HORIZON_LOC = {
    "Revenue_Forecast": ("I&D", "C7"),
    "HLV_CIS_Roll-Up": ("Params", "C6"),
}

# Source files the refreshes READ (probed from each workbook's Power Query M:
# all LOCAL, no live NetSuite, no web calls, no credentials).
# Pre-flight checks presence only. FRESHNESS is a manual data-hygiene step:
# the CIS CSVs are manual NetSuite saved-search exports (closed periods
# only, by the search filters), and the PDW files are the Node Orchestrator's
# output. Refresh is idempotent until those inputs change.
SOURCE_DEPENDENCIES = [
    ("HLV_CIS.csv (NetSuite export)", rf"{SOURCE_ROOT}\DN_NS_CIS\HLV\HLV_CIS.csv"),
    ("HLV_CIS_BP.csv (NetSuite export, feeds BP)",
     rf"{SOURCE_ROOT}\DN_NS_CIS\PRACTICE\HLV_CIS_BP.csv"),
    ("Revenue.xlsx (PDW)", rf"{PDW_ROOT}\Financials\Forecasting\Revenue\Revenue.xlsx"),
    ("Pipeline.xlsx (PDW)", rf"{PDW_ROOT}\Pipeline\Pipeline.xlsx"),
    ("FY26_BDGT.xlsx (PDW)", rf"{PDW_ROOT}\Financials\Budget\FY26_BDGT.xlsx"),
]

# Excel acquisition anchor: per-user OS temp dir, same convention
# as the Node Orchestrator's flat paths.py. run_model_chain passes this to
# open_excel explicitly, so both orchestrators share one anchor location.
ATTACH_ANCHOR = os.path.join(tempfile.gettempdir(), "_excel_attach_anchor.xlsx")
