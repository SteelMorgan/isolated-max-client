param(
    [string]$ConnectionFile = (Join-Path $PSScriptRoot '..\..\state\max-box\connection.json')
)

. (Join-Path $PSScriptRoot 'common.ps1')

if (-not (Test-Path $ConnectionFile)) {
    throw "Connection file not found: $ConnectionFile`nRun install-max.bat first."
}

$conn = Get-Content $ConnectionFile -Raw | ConvertFrom-Json
if (-not (Test-Path $conn.xpra_password_file)) {
    throw "Xpra password file not found: $($conn.xpra_password_file)"
}

$xpra = Get-XpraPath
if (-not $xpra) {
    throw 'Xpra client was not found. Run install-max.bat again or install Xpra for Windows.'
}

$target = "tcp://$($conn.vm_ip):$($conn.xpra_port)/"
$xpraArgs = @('attach', $target, "--password-file=$($conn.xpra_password_file)")
& $xpra @xpraArgs
exit $LASTEXITCODE
