@echo off
cd /d "%~dp0"
rem Opens the PrintNow controller window. Keep the small console window open
rem (it starts minimized); closing it stops the print server and the tunnel.
if /i not "%~1"=="run" (
    start "PrintNow Controller" /min cmd /c ""%~f0" run"
    exit /b
)
if exist ".venv\Scripts\activate.bat" call ".venv\Scripts\activate.bat"
python controller.py
if errorlevel 1 pause
