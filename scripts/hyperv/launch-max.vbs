' Hidden launcher for launch-max.ps1 — avoids the brief PowerShell console
' flash that occurs on Windows 11 even with -WindowStyle Hidden when started
' from a .lnk shortcut. WScript.Shell.Run with intWindowStyle=0 hides the
' console reliably. bWaitOnReturn=False returns immediately.

' Args: 0 = ConnectionFile path, 1 = XpraPath
If WScript.Arguments.Count < 2 Then
    MsgBox "launch-max.vbs expects: <ConnectionFile> <XpraPath>", 48, "MAX Messenger"
    WScript.Quit 1
End If

Dim shell, scriptDir, ps1, connFile, xpraPath, cmd
Set shell = CreateObject("WScript.Shell")

scriptDir = CreateObject("Scripting.FileSystemObject").GetParentFolderName(WScript.ScriptFullName)
ps1 = scriptDir & "\launch-max.ps1"
connFile = WScript.Arguments(0)
xpraPath = WScript.Arguments(1)

cmd = "powershell.exe -NoProfile -ExecutionPolicy Bypass -File """ & ps1 & """" _
      & " -ConnectionFile """ & connFile & """" _
      & " -XpraPath """ & xpraPath & """"

shell.Run cmd, 0, False
