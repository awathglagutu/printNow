@echo off
setlocal
cd /d "%~dp0"

if not exist ".env" (
    if not exist ".env.example" (
        echo Missing .env.example. Cannot create local settings.
        pause
        exit /b 1
    )
    copy /Y ".env.example" ".env" >nul
    echo Created .env from .env.example.
    echo Edit .env and replace PRINT_PIN with a strong private PIN before sharing the tunnel URL.
    echo DRY_RUN=false sends jobs to the physical printer. Set DRY_RUN=true to simulate.
    pause
)

if not exist "bin\SumatraPDF.exe" (
    echo Missing bin\SumatraPDF.exe. Add the portable SumatraPDF executable, then retry.
    pause
    exit /b 1
)

findstr /b /c:"PRINT_PIN=" ".env" >nul
if errorlevel 1 (
    echo .env must define PRINT_PIN before starting a remote tunnel.
    pause
    exit /b 1
)
findstr /x /c:"PRINT_PIN=change-this-to-a-strong-pin" ".env" >nul
if not errorlevel 1 (
    echo Replace the sample PRINT_PIN in .env before starting a remote tunnel.
    pause
    exit /b 1
)
findstr /x /c:"PRINT_PIN=123456" ".env" >nul
if not errorlevel 1 (
    echo Replace the default PRINT_PIN in .env before starting a remote tunnel.
    pause
    exit /b 1
)

if exist ".venv\Scripts\activate.bat" call ".venv\Scripts\activate.bat"

where cloudflared >nul 2>&1
if errorlevel 1 (
    echo cloudflared was not found on PATH. Install it, then retry.
    pause
    exit /b 1
)

set "TUNNEL_COMMAND=cloudflared tunnel --url http://127.0.0.1:8000"
for /f "usebackq tokens=1,* delims==" %%A in (`findstr /b "TUNNEL_COMMAND=" .env`) do set "TUNNEL_COMMAND=%%B"

rem An old print server left running would keep port 8000, the new one would
rem exit at once, and the old code would keep answering (e.g. "Field required").
rem Stop an earlier PrintNow (python) server first; refuse if another program has the port.
echo Checking for an old print server on port 8000...
rem try/catch + "exit 0": when nothing uses the port, Get-NetTCPConnection reports
rem "not found", which otherwise makes PowerShell exit with code 1.
powershell -NoProfile -Command "try { $found = @(Get-NetTCPConnection -LocalPort 8000 -State Listen -ErrorAction Stop) } catch { $found = @() }; foreach ($c in $found) { $p = Get-Process -Id $c.OwningProcess -ErrorAction SilentlyContinue; if ($p -and $p.ProcessName -like 'python*') { Write-Host ('Stopping the old print server (PID ' + $p.Id + ')...'); Stop-Process -Id $p.Id -Force; Start-Sleep -Seconds 1 } elseif ($p) { Write-Host ('Port 8000 is used by ' + $p.ProcessName + ' (PID ' + $p.Id + '). Close that program, then run start.bat again.'); exit 1 } }; exit 0"
if errorlevel 1 (
    echo Could not free port 8000. See the message above.
    pause
    exit /b 1
)

rem /k keeps the server window open if it crashes, so the error can be read.
start "Remote Print Server" /min cmd /k "python main.py"

echo Starting the print server...
rem Wait until the new server answers before opening the tunnel.
powershell -NoProfile -Command "for ($i = 0; $i -lt 30; $i++) { try { $h = Invoke-RestMethod -Uri 'http://127.0.0.1:8000/api/health' -TimeoutSec 2; Write-Host ('Print server running (version ' + $h.version + ').'); exit 0 } catch { Start-Sleep -Milliseconds 500 } }; Write-Host 'The print server did not start. Open the Remote Print Server window on the taskbar to see the error.'; exit 1"
if errorlevel 1 (
    pause
    exit /b 1
)
echo Starting tunnel. Keep this window open to keep the public URL active.
rem promo_link.ps1 shows the tunnel output as before and, once the public URL
rem appears, writes mesej_promosi.txt from mesej_template.txt with the link filled in.
%TUNNEL_COMMAND% 2>&1 | powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0promo_link.ps1"

endlocal
