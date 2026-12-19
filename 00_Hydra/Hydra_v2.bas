Option Explicit

'==============================================================================
' SOURCE DATA UPDATER - DATA NODES
' PROJECT HYDRA v2
' ROOT: CERBERUS
' MASTER MACRO MODULE
'
' One button per node: opens every source report that node reads, so the
' exports can be refreshed before Cerberus runs. Account, report and
' saved-search identifiers are placeholders; substitute your own tenant's.
'==============================================================================

' Folder holding the runner .cmd files (see 01_Runners).
Private Const RUNNERS_DIR As String = "C:\FPA\03_Cerberus\01_Runners\"

'==============================================================================
' DN_HS_PLMD
'==============================================================================

Public Sub DN_HS_PLMD()

' Disable UI
Application.DisplayAlerts = False
Application.DisplayStatusBar = False
Application.ScreenUpdating = False

Dim url As String

' NetSuite: tentative deals dataset
url = "https://<account-id>.app.netsuite.com/app/common/report/dataset.nl?dataset=<dataset-id>"
ThisWorkbook.FollowHyperlink url

' Reset UI
Application.DisplayAlerts = True
Application.DisplayStatusBar = True
Application.ScreenUpdating = True

End Sub
'------------------------------------------------------------------------------

' Launches the HubSpot opportunities pull (published separately as
' hubspot-opportunities-pull), which writes the hs_opp.csv this node reads.
Public Sub Run_HS_Opp()
    Dim q As String, runner As String
    q = Chr$(34)
    runner = RUNNERS_DIR & "run_hs_opp.cmd"
    On Error GoTo Fail
    Shell Environ$("ComSpec") & " /c " & q & q & runner & q & q, vbNormalFocus
    Exit Sub
Fail:
    MsgBox "Run_HS_Opp could not launch:" & vbCrLf & _
           "Err " & Err.Number & " - " & Err.Description, _
           vbExclamation, "Launcher error"
End Sub
'------------------------------------------------------------------------------

'==============================================================================
' DN_NS_AB_REV
'==============================================================================

Public Sub DN_NS_AB_REV()

' Disable UI
Application.DisplayAlerts = False
Application.DisplayStatusBar = False
Application.ScreenUpdating = False

Dim url As String

' NetSuite: monthly consolidated income statement by practice
url = "https://<account-id>.app.netsuite.com/app/common/search/search.nl?cu=T&e=T&id=<saved-search-id>"
ThisWorkbook.FollowHyperlink url

' NetSuite: billable allocations export
url = "https://<account-id>.app.netsuite.com/app/common/report/dataset.nl?dataset=<dataset-id>"
ThisWorkbook.FollowHyperlink url

' NetSuite: billable actuals export
url = "https://<account-id>.app.netsuite.com/app/common/report/dataset.nl?dataset=<dataset-id>"
ThisWorkbook.FollowHyperlink url

' NetSuite: monthly consolidated income statement
url = "https://<account-id>.app.netsuite.com/app/common/search/search.nl?cu=T&e=T&id=<saved-search-id>"
ThisWorkbook.FollowHyperlink url

' NetSuite: revenue by client report
url = "https://<account-id>.app.netsuite.com/app/reporting/reportrunner.nl?cr=<report-id>&reload=T"
ThisWorkbook.FollowHyperlink url

' Reset UI
Application.DisplayAlerts = True
Application.DisplayStatusBar = True
Application.ScreenUpdating = True

End Sub
'------------------------------------------------------------------------------

'==============================================================================
' DN_HRIS_CoLF
'==============================================================================

Public Sub DN_HRIS_CoLF()

' Disable UI
Application.DisplayAlerts = False
Application.DisplayStatusBar = False
Application.ScreenUpdating = False

Dim url As String

' NetSuite: contractor labor allocations export
url = "https://<account-id>.app.netsuite.com/app/common/report/dataset.nl?dataset=<dataset-id>"
ThisWorkbook.FollowHyperlink url

' Deel: worker roster export
url = "https://app.deel.com/analytics/reports/editor/<report-id>"
ThisWorkbook.FollowHyperlink url

' NetSuite: consolidated income statement
url = "https://<account-id>.app.netsuite.com/app/common/search/search.nl?cu=T&e=T&id=<saved-search-id>"
ThisWorkbook.FollowHyperlink url

' Reset UI
Application.DisplayAlerts = True
Application.DisplayStatusBar = True
Application.ScreenUpdating = True

End Sub
'------------------------------------------------------------------------------
