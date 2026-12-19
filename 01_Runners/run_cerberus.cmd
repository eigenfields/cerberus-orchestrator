@echo off
REM Cerberus -- refresh all 3 super nodes + GLOBAL GATE, then (on GO) a two-phase
REM stage-all/promote-all publish of Revenue.xlsx + Pipeline.xlsx + CoL.xlsx.
REM Double-click to run. Close any open PDW workbook in Excel first.
setlocal
cd /d "%~dp0..\02_Scripts\00_Node_Orchestrator"
echo ########################################################################
echo   CERBERUS -- refresh + global gate + two-phase PDW publish
echo ########################################################################
py run_cerberus.py %*
set RC=%ERRORLEVEL%
echo.
echo (exit code %RC%)
echo   0 = published   10/20 = phase 1   30 = GATE HELD   40 = publish refused   50 = PARTIAL (reconcile)
pause
