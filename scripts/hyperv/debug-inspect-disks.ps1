# debug-inspect-disks.ps1 — Diagnostic: mount VM disks and inspect contents
# Run from elevated PowerShell. VM must be stopped.
[CmdletBinding()]
param(
    [string]$VmName = 'max-box',
    [string]$StateDir = '.\state'
)

$ErrorActionPreference = 'Stop'
$ProjectRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$VmDir = Join-Path (Join-Path $ProjectRoot $StateDir) "vms\$VmName"

$configVhdx = Join-Path $VmDir "$VmName-config.vhdx"
$osVhdx = Join-Path $VmDir "$VmName-os.vhdx"

# --- Stop VM if running ---
$vm = Get-VM -Name $VmName -ErrorAction SilentlyContinue
if ($vm -and $vm.State -ne 'Off') {
    Write-Host "Stopping VM $VmName..."
    Stop-VM -Name $VmName -TurnOff -Force
    Start-Sleep -Seconds 2
}

# --- Inspect SEEDCFG config disk (FAT32) ---
Write-Host ''
Write-Host '===== SEEDCFG CONFIG DISK =====' -ForegroundColor Cyan
if (-not (Test-Path $configVhdx)) {
    Write-Host "Config disk not found: $configVhdx" -ForegroundColor Red
} else {
    Write-Host "Mounting $configVhdx..."
    $disk = Mount-VHD -Path (Resolve-Path $configVhdx).Path -PassThru
    try {
        $diskNum = $disk.DiskNumber
        $part = Get-Partition -DiskNumber $diskNum -ErrorAction SilentlyContinue |
                Where-Object { $_.Type -ne 'Reserved' } | Select-Object -First 1
        if (-not $part) {
            Write-Host "No partition found on config disk" -ForegroundColor Red
        } else {
            $hadLetter = [bool]$part.DriveLetter
            if (-not $part.DriveLetter) {
                $part | Set-Partition -NewDriveLetter Z -ErrorAction SilentlyContinue
                $part = Get-Partition -DiskNumber $diskNum | Where-Object { $_.Type -ne 'Reserved' } | Select-Object -First 1
            }
            $root = "$($part.DriveLetter):\"
            Write-Host "Mounted at: $root"
            Write-Host ''
            Write-Host '--- Files on SEEDCFG ---'
            Get-ChildItem $root -ErrorAction SilentlyContinue | ForEach-Object {
                Write-Host ("  {0}  ({1} bytes)" -f $_.Name, $_.Length)
            }
            Write-Host ''
            foreach ($f in @('firstboot.env','authorized_keys','xpra-password.txt')) {
                $p = Join-Path $root $f
                if (Test-Path $p) {
                    Write-Host "--- $f ---" -ForegroundColor Yellow
                    Get-Content $p
                    Write-Host ''
                } else {
                    Write-Host "--- $f --- NOT FOUND" -ForegroundColor Red
                }
            }
        }
    } finally {
        Dismount-VHD -Path (Resolve-Path $configVhdx).Path -ErrorAction SilentlyContinue
    }
}

# --- Inspect OS disk via WSL (ext4) ---
Write-Host ''
Write-Host '===== OS DISK (via WSL) =====' -ForegroundColor Cyan
if (-not (Test-Path $osVhdx)) {
    Write-Host "OS disk not found: $osVhdx" -ForegroundColor Red
} elseif (-not (Get-Command wsl.exe -ErrorAction SilentlyContinue)) {
    Write-Host "WSL not available - cannot inspect ext4 OS disk" -ForegroundColor Yellow
} else {
    $osVhdxFull = (Resolve-Path $osVhdx).Path
    Write-Host "Mounting $osVhdxFull via WSL --mount --vhd..."

    try {
        # Mount VHD directly via WSL (no PowerShell Mount-VHD needed)
        $wslMountResult = & wsl.exe --mount --vhd $osVhdxFull --partition 2 --type ext4 --options ro 2>&1
        if ($LASTEXITCODE -eq 0) {
            Write-Host "WSL mount OK (partition 2, ext4, readonly)"

            $bashScript = @'
#!/bin/sh
# WSL --mount with --partition mounts under /mnt/wsl/<disk>/
# Find the mount point
MNT=""
for candidate in /mnt/wsl/PhysicalDrive2p2 /mnt/wsl/PhysicalDrive2 /mnt/wsl; do
    if [ -f "$candidate/etc/hostname" ]; then
        MNT="$candidate"
        break
    fi
done

if [ -z "$MNT" ]; then
    echo "Could not find mounted root. Checking mount points:"
    mount 2>/dev/null | grep -i phys
    df -h 2>/dev/null | grep -i phys
    ls /mnt/wsl/ 2>/dev/null
    exit 1
fi

echo "Root filesystem at: $MNT"

echo ""
echo "--- /etc/hostname ---"
cat "$MNT/etc/hostname" 2>/dev/null

echo ""
echo "--- /etc/shadow (seed user line) ---"
grep '^seed:' "$MNT/etc/shadow" 2>/dev/null || echo "user 'seed' not found in shadow"

echo ""
echo "--- /home/seed/.ssh/authorized_keys ---"
cat "$MNT/home/seed/.ssh/authorized_keys" 2>/dev/null || echo "authorized_keys NOT FOUND"

echo ""
echo "--- /var/lib/seed-firstboot.done ---"
ls -la "$MNT/var/lib/seed-firstboot.done" 2>/dev/null || echo "firstboot NOT completed"

echo ""
echo "--- /etc/systemd/system/seed-firstboot.service ---"
cat "$MNT/etc/systemd/system/seed-firstboot.service" 2>/dev/null || echo "seed-firstboot.service NOT FOUND"

echo ""
echo "--- /usr/local/lib/seed-firstboot/ ---"
ls -la "$MNT/usr/local/lib/seed-firstboot/" 2>/dev/null || echo "seed-firstboot dir NOT FOUND"

echo ""
echo "--- /etc/systemd/network/ ---"
ls -la "$MNT/etc/systemd/network/" 2>/dev/null

echo ""
echo "--- /etc/ssh/sshd_config.d/ ---"
ls -la "$MNT/etc/ssh/sshd_config.d/" 2>/dev/null
cat "$MNT/etc/ssh/sshd_config.d/"*.conf 2>/dev/null

echo ""
echo "--- systemd multi-user.target.wants (enabled services) ---"
ls "$MNT/etc/systemd/system/multi-user.target.wants/" 2>/dev/null

echo ""
echo "--- /etc/passwd (seed user) ---"
grep '^seed:' "$MNT/etc/passwd" 2>/dev/null || echo "user 'seed' not found in passwd"

echo ""
echo "--- postinstall marker: /root/seed-installer/ ---"
ls -la "$MNT/root/seed-installer/" 2>/dev/null || echo "seed-installer dir NOT FOUND"
'@

            $scriptPath = Join-Path $VmDir 'debug-wsl-inspect.sh'
            [System.IO.File]::WriteAllText($scriptPath, $bashScript.Replace("`r`n", "`n"))
            $wslPath = & wsl.exe wslpath ($scriptPath -replace '\\','/')
            & wsl.exe sh $wslPath
            & wsl.exe --unmount --vhd $osVhdxFull 2>$null
        } else {
            Write-Host "wsl --mount --vhd failed: $wslMountResult" -ForegroundColor Yellow
            Write-Host "Ensure WSL2 is installed and a distro is available." -ForegroundColor Yellow
        }
    } finally {
        & wsl.exe --unmount --vhd $osVhdxFull 2>$null
    }
}

# --- ISO Cache ---
Write-Host ''
Write-Host '===== ISO CACHE =====' -ForegroundColor Cyan
$seedRepo = $env:SEED_REPO_PATH
if (-not $seedRepo) { $seedRepo = Join-Path (Split-Path $ProjectRoot) 'ubuntu-server-ssh-seed' }
$seedCacheDir = Join-Path $seedRepo 'downloads\_iso-cache'
$seedStateIso = Join-Path $seedRepo 'state\image-build'
foreach ($dir in @($seedCacheDir, $seedStateIso)) {
    if (Test-Path $dir) {
        Write-Host "Cache: $dir"
        Get-ChildItem $dir -ErrorAction SilentlyContinue | ForEach-Object {
            $sizeMB = [math]::Round($_.Length / 1MB, 1)
            Write-Host ("  {0}  ({1} MB, {2})" -f $_.Name, $sizeMB, $_.LastWriteTime)
        }
    }
}

Write-Host ''
Write-Host 'Done.' -ForegroundColor Green
