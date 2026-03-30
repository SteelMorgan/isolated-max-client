@echo off
:: Temporarily enables clipboard paste into MAX VM for 30 seconds
:: After timeout, clipboard direction reverts to VM-to-host only

set XPRA="C:\Program Files\Xpra\xpra_cmd.exe"
set TARGET=tcp://192.168.251.2:14500/

echo Enabling paste into MAX for 30 seconds...
%XPRA% control %TARGET% set-setting clipboard-direction both 2>nul
if errorlevel 1 (
    echo Failed. Is MAX running?
    pause
    exit /b 1
)
echo Clipboard: BOTH directions active. Paste now.
timeout /t 30 /nobreak >nul
%XPRA% control %TARGET% set-setting clipboard-direction to-client 2>nul
echo Clipboard: back to VM-to-host only.
