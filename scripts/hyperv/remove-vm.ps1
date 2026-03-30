# remove-vm.ps1 — Remove MAX VM and all its state (disks, SSH keys, known_hosts)
# Run from ELEVATED PowerShell.
[CmdletBinding()]
param(
    [string]$VmName = 'max-box',
    [string]$StateDir = 'state',
    [string]$SecretsDir = 'secrets'
)

$ErrorActionPreference = 'Stop'
$ProjectRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)

$vmDir = Join-Path $ProjectRoot "$StateDir\vms\$VmName"
$sshDir = Join-Path $ProjectRoot "$SecretsDir\ssh\$VmName"
$tempSshDir = Join-Path $env:TEMP 'seed-ssh'

# --- Stop and remove VM ---
$vm = Get-VM -Name $VmName -ErrorAction SilentlyContinue
if ($vm) {
    if ($vm.State -ne 'Off') {
        Write-Host "Stopping VM $VmName..."
        Stop-VM -Name $VmName -TurnOff -Force
        Start-Sleep -Seconds 2
    }
    Write-Host "Removing VM $VmName from Hyper-V..."
    Remove-VM -Name $VmName -Force
} else {
    Write-Host "VM $VmName not found in Hyper-V."
}

# --- Remove VM disks ---
if (Test-Path $vmDir) {
    Write-Host "Removing VM disks: $vmDir"
    Remove-Item -LiteralPath $vmDir -Recurse -Force -ErrorAction SilentlyContinue
    if (Test-Path $vmDir) {
        Write-Host "  Some files locked, retrying in 3s..." -ForegroundColor Yellow
        Start-Sleep -Seconds 3
        Remove-Item -LiteralPath $vmDir -Recurse -Force -ErrorAction SilentlyContinue
    }
} else {
    Write-Host "VM directory not found: $vmDir"
}

# --- Remove SSH known_hosts (keep keypair for reuse) ---
$knownHosts = Join-Path $sshDir 'known_hosts'
if (Test-Path $knownHosts) {
    Write-Host "Removing known_hosts: $knownHosts"
    Remove-Item -Force $knownHosts
}

# --- Remove temp SSH config ---
if (Test-Path $tempSshDir) {
    Write-Host "Cleaning temp SSH configs: $tempSshDir"
    Remove-Item -LiteralPath $tempSshDir -Recurse -Force -ErrorAction SilentlyContinue
}

Write-Host ""
Write-Host "Done. VM $VmName removed." -ForegroundColor Green
Write-Host "SSH keypair preserved at: $sshDir"
Write-Host ""
Write-Host "To reinstall: & '$ProjectRoot\install-max.bat'"
