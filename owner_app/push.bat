@echo off
cd /d "%~dp0"
set "ADB=%LOCALAPPDATA%\Android\Sdk\platform-tools\adb.exe"

echo [1/3] Building debug APK...
call flutter build apk --debug
if %errorlevel% neq 0 (
    echo Build failed!
    pause
    exit /b %errorlevel%
)

echo [2/3] Pushing APK to tablet Download folder...
"%ADB%" push "build\app\outputs\flutter-apk\app-debug.apk" "/sdcard/Download/printnow.apk"
if %errorlevel% neq 0 (
    echo ADB push failed! Check USB debugging and cable connection.
    pause
    exit /b %errorlevel%
)

echo [3/3] Refreshing tablet media index...
"%ADB%" shell am broadcast -a android.intent.action.MEDIA_SCANNER_SCAN_FILE -d file:///storage/emulated/0/Download/printnow.apk

echo Success! File pushed and indexed at /sdcard/Download/printnow.apk
pause