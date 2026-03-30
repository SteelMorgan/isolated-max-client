# debug-inspect-shadow.ps1 — Check rendered postinstall.sh and shadow on OS disk
# Run from ELEVATED PowerShell. VM must be stopped/deleted.
[CmdletBinding()]
param(
    [string]$OsVhdx = 'D:\My Projects\Projects Another\self-max-client\state\vms\max-box\max-box-os.vhdx'
)

$ErrorActionPreference = 'Stop'

function wsl-run([string]$cmd) {
    & wsl.exe -d docker-desktop sh -c $cmd 2>&1
}

& wsl.exe --unmount 2>$null

Write-Host "Mounting..." -ForegroundColor Cyan
$result = & wsl.exe --mount --vhd (Resolve-Path $OsVhdx).Path --partition 2 --type ext4 --options ro 2>&1
if ($LASTEXITCODE -ne 0) { Write-Host "Mount failed: $result" -ForegroundColor Red; exit 1 }

$mnt = (wsl-run "find /mnt/host/wsl -maxdepth 3 -path '*/etc/shadow' -not -path '*/distro/*' -not -path '*/docker-desktop*' -type f 2>/dev/null | head -1").Trim() -replace '/etc/shadow$',''

if (-not $mnt) { Write-Host "Mount point not found" -ForegroundColor Red; & wsl.exe --unmount 2>$null; exit 1 }
Write-Host "Root: $mnt" -ForegroundColor Green
Write-Host ""

Write-Host "===== /etc/shadow (full) =====" -ForegroundColor Yellow
wsl-run "cat $mnt/etc/shadow"
Write-Host ""

Write-Host "===== /root/seed-installer/ (listing) =====" -ForegroundColor Yellow
wsl-run "ls -la $mnt/root/seed-installer/ 2>/dev/null || echo NOT_FOUND"
Write-Host ""

Write-Host "===== /root/seed-installer/postinstall.sh (rendered) =====" -ForegroundColor Yellow
wsl-run "cat $mnt/root/seed-installer/postinstall.sh 2>/dev/null || echo NOT_FOUND"
Write-Host ""

Write-Host "===== /root/seed-installer/seed-firstboot.sh =====" -ForegroundColor Yellow
wsl-run "cat $mnt/root/seed-installer/seed-firstboot.sh 2>/dev/null || echo NOT_FOUND"
Write-Host ""

Write-Host "Unmounting..." -ForegroundColor Cyan
& wsl.exe --unmount 2>$null
Write-Host "Done." -ForegroundColor Green
