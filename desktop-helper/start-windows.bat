@echo off
setlocal
where py >nul 2>nul
if %errorlevel%==0 (
  py -3 mornye_helper.py
) else (
  python mornye_helper.py
)
if errorlevel 1 (
  echo.
  echo Could not start Mornye PC Helper. Install Python 3.10 or later and retry.
  pause
)
