@echo off
REM Model Orchestrator -- refresh the 2 model workbooks (Revenue_Forecast, then
REM HLV_CIS_Roll-Up) in dependency order: open, refresh, full rebuild, then save.
REM Publishes nothing. If you need fresh PDW inputs, run Cerberus FIRST (the
REM Roll-Up reads Revenue_Forecast, which reads the PDW). Close any model workbook in
REM Excel first. Double-click to run.
setlocal
cd /d "%~dp0..\02_Scripts\01_Model_Orchestrator"
echo ########################################################################
echo   MODEL ORCHESTRATOR -- refresh 2 model workbooks in dependency order
echo ########################################################################
py run_model_chain.py %*
set RC=%ERRORLEVEL%
echo.
echo (exit code %RC%)
echo   0 = refreshed   10 = preflight   11 = model open   20 = COM/refresh   22 = timeout   24 = query failed   30 = validation
pause
