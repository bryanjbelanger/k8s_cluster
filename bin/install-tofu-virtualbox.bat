@echo off
setlocal EnableDelayedExpansion
:: install-tofu-virtualbox.bat
:: Installs OpenTofu and Oracle VirtualBox on Windows 11 via winget.

:: --- Require admin (VirtualBox installs a kernel driver) ---
net session >nul 2>&1
if %errorlevel% neq 0 (
    echo This script needs Administrator rights. Relaunching elevated...
    powershell -NoProfile -Command "Start-Process -FilePath '%~f0' -Verb RunAs"
    exit /b
)

:: --- Check winget is available (ships with Win 11 as "App Installer") ---
where winget >nul 2>&1
if %errorlevel% neq 0 (
    echo ERROR: winget not found. Install "App Installer" from the Microsoft Store, then re-run.
    pause
    exit /b 1
)

echo.
echo === Installing Microsoft VC++ Redistributable (required by VirtualBox 7.x) ===
winget install --id Microsoft.VCRedist.2015+.x64 --exact --silent --accept-source-agreements --accept-package-agreements
if %errorlevel% neq 0 echo   (nonzero exit %errorlevel% - may already be installed, continuing)

echo.
echo === Installing OpenTofu ===
winget install --id OpenTofu.Tofu --exact --silent --accept-source-agreements --accept-package-agreements
if %errorlevel% neq 0 echo   (nonzero exit %errorlevel% - may already be installed, continuing)

echo.
echo === Installing Oracle VirtualBox ===
winget install --id Oracle.VirtualBox --exact --silent --accept-source-agreements --accept-package-agreements
if %errorlevel% neq 0 echo   (nonzero exit %errorlevel% - may already be installed, continuing)

:: --- Add VirtualBox to the system PATH (its installer doesn't) ---
set "VBOX_DIR=C:\Program Files\Oracle\VirtualBox"
if exist "%VBOX_DIR%\VBoxManage.exe" (
    echo %PATH% | find /i "%VBOX_DIR%" >nul
    if !errorlevel! neq 0 (
        echo Adding VirtualBox to system PATH...
        setx /M PATH "%PATH%;%VBOX_DIR%"
    )
)

echo.
echo === Done ===
echo Open a NEW terminal, then verify with:
echo   tofu version
echo   VBoxManage --version
pause
