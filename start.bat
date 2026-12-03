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

start "Remote Print Server" /min cmd /c "python main.py"
timeout /t 2 /nobreak >nul
echo Starting tunnel. Keep this window open to keep the public URL active.
call %TUNNEL_COMMAND%

endlocal
