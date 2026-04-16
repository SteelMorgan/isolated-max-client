[CmdletBinding()]
param(
    [string]$ConnectionFile,
    [string]$XpraPath,
    [int]$WaitTimeoutSec = 120
)

$ErrorActionPreference = 'Stop'

$conn = Get-Content $ConnectionFile -Raw | ConvertFrom-Json
$vmIp = $conn.vm_ip
$port = [int]$conn.xpra_port
$pwdFile = [System.IO.Path]::GetFullPath($conn.xpra_password_file)

# Wait for xpra TCP port: VM may still be booting / max-box.service not ready yet.
$deadline = (Get-Date).AddSeconds($WaitTimeoutSec)
$ready = $false
while ((Get-Date) -lt $deadline) {
    try {
        $client = New-Object System.Net.Sockets.TcpClient
        $iar = $client.BeginConnect($vmIp, $port, $null, $null)
        if ($iar.AsyncWaitHandle.WaitOne(2000, $false) -and $client.Connected) {
            $client.EndConnect($iar)
            $client.Close()
            $ready = $true
            break
        }
        $client.Close()
    } catch {}
    Start-Sleep -Milliseconds 1000
}

if (-not $ready) {
    Add-Type -AssemblyName PresentationFramework
    [System.Windows.MessageBox]::Show(
        ("MAX VM is not reachable at {0}:{1} after {2}s. Start the VM in Hyper-V Manager and try again." -f $vmIp, $port, $WaitTimeoutSec),
        'MAX Messenger',
        'OK',
        'Warning') | Out-Null
    exit 1
}

# Build a single command line: Start-Process -ArgumentList @() doesn't quote
# elements containing both '=' and spaces correctly on every PowerShell
# version, which breaks --password-file=C:\path with spaces\x.txt.
$cmdline = 'attach "tcp://{0}:{1}/" "--password-file={2}" --clipboard=yes --clipboard-direction=to-client' -f $vmIp, $port, $pwdFile

Start-Process -FilePath $XpraPath -ArgumentList $cmdline | Out-Null
