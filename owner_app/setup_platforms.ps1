# Generates the Android/iOS platform folders and applies the settings that
# local_auth, flutter_secure_storage and pdfrx need. Safe to run more than once.
#   powershell -ExecutionPolicy Bypass -File setup_platforms.ps1
$ErrorActionPreference = 'Stop'
Set-Location $PSScriptRoot

function Write-Utf8($Path, $Text) { [IO.File]::WriteAllText((Resolve-Path $Path), $Text) }

if (-not (Get-Command flutter -ErrorAction SilentlyContinue)) {
    Write-Error 'flutter is not on PATH. Install Flutter first: https://docs.flutter.dev/get-started/install'
}

# 1. Platform scaffolding (existing files such as lib/ and pubspec.yaml are kept).
flutter create --org com.printnow --project-name printnow_owner --platforms android,ios .
# The template's counter-app test refers to a MyApp class this project doesn't have.
if ((Test-Path 'test/widget_test.dart') -and ((Get-Content 'test/widget_test.dart' -Raw) -match 'MyApp')) {
    Remove-Item 'test/widget_test.dart'
}

# 2. Android: local_auth needs FlutterFragmentActivity.
$activity = Get-ChildItem -Recurse 'android/app/src/main' -Include 'MainActivity.kt', 'MainActivity.java' | Select-Object -First 1
if ($activity) {
    $code = Get-Content $activity.FullName -Raw
    $code = $code -replace 'io\.flutter\.embedding\.android\.FlutterActivity\b', 'io.flutter.embedding.android.FlutterFragmentActivity'
    $code = $code -replace ':\s*FlutterActivity\(\)', ': FlutterFragmentActivity()'
    $code = $code -replace 'extends FlutterActivity\b', 'extends FlutterFragmentActivity'
    Write-Utf8 $activity.FullName $code
    Write-Host "Patched $($activity.Name) -> FlutterFragmentActivity"
}

# 3. Android manifest: permissions, label, no cloud backup of secure-storage keys.
$manifestPath = 'android/app/src/main/AndroidManifest.xml'
$manifest = Get-Content $manifestPath -Raw
foreach ($perm in @('android.permission.INTERNET', 'android.permission.USE_BIOMETRIC')) {
    if ($manifest -notmatch [regex]::Escape($perm)) {
        $manifest = $manifest -replace '(\s*)<application', "`$1<uses-permission android:name=`"$perm`" />`$1<application"
    }
}
$manifest = $manifest -replace 'android:label="printnow_owner"', 'android:label="PrintNow Owner"'
if ($manifest -notmatch 'android:allowBackup') {
    $manifest = $manifest -replace '<application', '<application android:allowBackup="false"'
}
Write-Utf8 $manifestPath $manifest
Write-Host 'Patched AndroidManifest.xml'

# 4. Android minSdk 24 (local_auth requirement).
foreach ($gradle in @('android/app/build.gradle.kts', 'android/app/build.gradle')) {
    if (Test-Path $gradle) {
        $text = Get-Content $gradle -Raw
        $text = $text -replace 'minSdk\s*=\s*flutter\.minSdkVersion', 'minSdk = 24'
        $text = $text -replace 'minSdkVersion\s+flutter\.minSdkVersion', 'minSdkVersion 24'
        Write-Utf8 $gradle $text
        Write-Host "Patched $gradle (minSdk 24)"
    }
}

# 5. iOS: Face ID prompt text, deployment target 15 for pdfrx.
$plistPath = 'ios/Runner/Info.plist'
if (Test-Path $plistPath) {
    $plist = Get-Content $plistPath -Raw
    if ($plist -notmatch 'NSFaceIDUsageDescription') {
        $plist = $plist -replace '</dict>\s*</plist>\s*$', "`t<key>NSFaceIDUsageDescription</key>`n`t<string>Unlock PrintNow Owner with Face ID.</string>`n</dict>`n</plist>`n"
        Write-Utf8 $plistPath $plist
        Write-Host 'Patched Info.plist (Face ID)'
    }
}
if (Test-Path 'ios/Podfile') {
    $pod = Get-Content 'ios/Podfile' -Raw
    $pod = $pod -replace "(?m)^#?\s*platform :ios, '[0-9.]+'", "platform :ios, '15.0'"
    Write-Utf8 'ios/Podfile' $pod
}

flutter pub get
Write-Host ''
Write-Host 'Done. Connect your phone and run:  flutter run --release'
