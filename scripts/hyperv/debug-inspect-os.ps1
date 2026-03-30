# debug-inspect-os.ps1 — Mount OS disk via WSL and inspect critical files
# Run from ELEVATED PowerShell. VM must be stopped/deleted.
[CmdletBinding()]
param(
    [string]$OsVhdx = 'D:\My Projects\Projects Another\self-max-client\state\vms\max-box\max-box-os.vhdx'
)

$ErrorActionPreference = 'Stop'

if (-not (Test-Path $OsVhdx)) {
    Write-Host "OS disk not found: $OsVhdx" -ForegroundColor Red
    exit 1
}

$OsVhdxFull = (Resolve-Path $OsVhdx).Path
Write-Host "Mounting $OsVhdxFull via WSL..." -ForegroundColor Cyan

# Helper: run a command inside WSL and return output
function wsl-run([string]$cmd) {
    & wsl.exe -d docker-desktop sh -c $cmd 2>&1
}

try {
    # Unmount first in case leftover from previous run
    & wsl.exe --unmount 2>$null

    $result = & wsl.exe --mount --vhd $OsVhdxFull --partition 2 --type ext4 --options ro 2>&1
    if ($LASTEXITCODE -ne 0) {
        Write-Host "wsl --mount failed: $result" -ForegroundColor Red
        exit 1
    }
    Write-Host "Mount OK" -ForegroundColor Green
    Write-Host ""

    # Find mount point — docker-desktop mounts under /mnt/host/wsl/<hash>
    $shadowPath = (wsl-run "find /mnt/host/wsl -maxdepth 3 -path '*/etc/shadow' -not -path '*/distro/*' -not -path '*/docker-desktop*' -type f 2>/dev/null | head -1").Trim()
    if (-not $shadowPath) {
        Write-Host "Mount point not found." -ForegroundColor Red
        wsl-run "find /mnt -maxdepth 5 -path '*/etc/shadow' -type f 2>/dev/null"
        exit 1
    }
    # Strip /etc/shadow to get root
    $mnt = $shadowPath -replace '/etc/shadow$', ''

    Write-Host "Found root at: $mnt" -ForegroundColor Green
    Write-Host ""

    # Step 2: inspect all critical files
    $checks = @(
        @{ Title = '1. /etc/shadow (seed user)';      Cmd = "grep '^seed:' $mnt/etc/shadow 2>/dev/null || echo NOT_FOUND" }
        @{ Title = '2. /etc/passwd (seed user)';       Cmd = "grep '^seed:' $mnt/etc/passwd 2>/dev/null || echo NOT_FOUND" }
        @{ Title = '3. authorized_keys';               Cmd = "cat $mnt/home/seed/.ssh/authorized_keys 2>/dev/null || echo NOT_FOUND" }
        @{ Title = '4. sshd_config.d';                 Cmd = "ls -la $mnt/etc/ssh/sshd_config.d/ 2>/dev/null; cat $mnt/etc/ssh/sshd_config.d/*.conf 2>/dev/null || echo none" }
        @{ Title = '5. hostname';                       Cmd = "cat $mnt/etc/hostname 2>/dev/null || echo NOT_FOUND" }
        @{ Title = '6. seed-firstboot.service';         Cmd = "cat $mnt/etc/systemd/system/seed-firstboot.service 2>/dev/null || echo NOT_FOUND" }
        @{ Title = '7. seed-firstboot scripts';         Cmd = "ls -la $mnt/usr/local/lib/seed-firstboot/ 2>/dev/null || echo NOT_FOUND" }
        @{ Title = '8. firstboot.done?';                Cmd = "ls -la $mnt/var/lib/seed-firstboot.done 2>/dev/null || echo NOT_COMPLETED" }
        @{ Title = '9. systemd-networkd configs';       Cmd = "ls $mnt/etc/systemd/network/ 2>/dev/null; echo ---; cat $mnt/etc/systemd/network/*.network 2>/dev/null" }
        @{ Title = '10. enabled services';              Cmd = "ls $mnt/etc/systemd/system/multi-user.target.wants/ 2>/dev/null" }
        @{ Title = '11. /etc/seed-config/';             Cmd = "ls -la $mnt/etc/seed-config/ 2>/dev/null || echo NOT_FOUND" }
        @{ Title = '12. cloud-init disabled?';          Cmd = "ls $mnt/etc/cloud/cloud-init.disabled 2>/dev/null || echo NOT_DISABLED" }
        @{ Title = '13. firstboot log (last 50)';       Cmd = "tail -50 $mnt/var/log/seed-firstboot.log 2>/dev/null || echo NO_LOG" }
        @{ Title = '14. SSH host keys';                 Cmd = "ls $mnt/etc/ssh/ssh_host_* 2>/dev/null || echo none" }
        @{ Title = '15. machine-id';                    Cmd = "cat $mnt/etc/machine-id 2>/dev/null; echo '(should be empty for clone)'" }
    )

    foreach ($check in $checks) {
        Write-Host "===== $($check.Title) =====" -ForegroundColor Yellow
        wsl-run $check.Cmd
        Write-Host ""
    }

    Write-Host "===== DONE =====" -ForegroundColor Green

} finally {
    Write-Host ""
    Write-Host "Unmounting..." -ForegroundColor Cyan
    & wsl.exe --unmount 2>$null
    Write-Host "Done."
}
