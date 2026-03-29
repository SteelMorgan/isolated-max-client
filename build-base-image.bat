@echo off
setlocal EnableDelayedExpansion
cd /d "%~dp0"

:: Detect first active physical network adapter
for /f "usebackq tokens=*" %%A in (`powershell.exe -NoProfile -Command "(Get-NetAdapter -Physical | Where-Object Status -eq 'Up' | Select-Object -First 1 -ExpandProperty Name)"`) do set "NIC=%%A"

if not defined NIC (
    echo No active physical network adapter found.
    echo Run Get-NetAdapter -Physical in PowerShell to see available adapters.
    pause
    exit /b 1
)

echo Using network adapter: %NIC%
echo.
echo Hyper-V switches (override with -SwitchName / -MgmtSwitchName):
echo   External: onec-external  (bound to physical NIC, provides LAN/internet)
echo   Mgmt:     onec-mgmt      (internal, host 192.168.251.1 ^<-^> VM 192.168.251.2)
echo.
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0scripts\hyperv\build-base-image.ps1" -NetAdapterName "%NIC%" -HoldOnExit -ForceRecreate %*
