[CmdletBinding()]
param(
    [string]$VmName = 'max-box',
    [string]$AdminUser = 'seed',
    [Parameter(Mandatory=$true)]
    [string]$NetAdapterName,
    [string]$SwitchName = 'onec-external',
    [string]$MgmtSwitchName = 'onec-mgmt',
    [string]$MgmtHostIp = '192.168.251.1',
    [string]$MgmtVmIp = '192.168.251.2',
    [int]$MgmtPrefixLength = 24,
    [string]$StateDir = '.\state',
    [string]$SecretsDir = '.\secrets',
    [string]$BaseImagePath = '',
    [int]$MemoryStartupGB = 2,
    [int]$MemoryMinimumGB = 1,
    [int]$MemoryMaximumGB = 3,
    [int]$ProcessorCount = 2,
    [ValidateSet('learn', 'enforce')]
    [string]$NetworkMode = 'enforce',
    [switch]$ForceRecreate,
    [switch]$PreflightOnly,
    [switch]$AutoInstallDependencies
)

. (Join-Path $PSScriptRoot 'common.ps1')

# --- MAX-specific helpers ---

function Get-CommandSourceOrNull([string]$Name) {
    $cmd = Get-Command $Name -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    return $null
}

function Add-PreflightResult([System.Collections.Generic.List[object]]$Results, [string]$Name, [string]$Status, [string]$Message) {
    $Results.Add([pscustomobject]@{
        Name = $Name
        Status = $Status
        Message = $Message
    }) | Out-Null
}

function Show-PreflightReport([object[]]$Results) {
    Write-Host ''
    Write-Host 'Preflight report'
    foreach ($item in $Results) {
        $icon = switch ($item.Status) {
            'PASS' { 'OK' }
            'WARN' { '!' }
            default { 'X' }
        }
        Write-Host ("{0} {1}: {2}" -f $icon, $item.Name, $item.Message)
    }
}

function Ensure-XpraClient([switch]$AutoInstall) {
    $path = Get-XpraPath
    if ($path) { return [string]$path }
    if (-not $AutoInstall) {
        throw 'Xpra client was not found. Re-run with -AutoInstallDependencies or use install.ps1 / install-max.bat.'
    }
    if (-not (Get-Command winget -ErrorAction SilentlyContinue)) {
        throw 'winget is not available, so Xpra cannot be installed automatically.'
    }

    Write-Step 'Installing Xpra client'
    $args = @('install','--id','xpra-org.xpra','-e','--accept-source-agreements','--accept-package-agreements','--silent')
    $process = Start-Process -FilePath 'winget.exe' -ArgumentList $args -Wait -NoNewWindow -PassThru
    if ($process.ExitCode -ne 0) {
        throw 'Failed to install Xpra client through winget.'
    }

    $path = Get-XpraPath
    if (-not $path) {
        throw 'Xpra appears to be installed, but its executable path could not be found.'
    }
    return [string]$path
}

function New-GuestEnvText([string]$TemplatePath, [string]$NetworkMode, [string]$XpraPassword) {
    $text = Get-Content $TemplatePath -Raw
    $text = [regex]::Replace($text, '(?m)^NETWORK_MODE=.*$', "NETWORK_MODE=$NetworkMode")
    $text = [regex]::Replace($text, '(?m)^XPRA_PASSWORD=.*$', "XPRA_PASSWORD=$XpraPassword")
    return $text.TrimEnd() + "`n"
}

function Save-ConnectionMetadata([string]$StatePath, [string]$VmName, [string]$VmIp, [string]$PasswordFile, [int]$Port) {
    $dir = Join-Path $StatePath $VmName
    New-Item -ItemType Directory -Force -Path $dir | Out-Null
    $obj = [ordered]@{
        vm_name = $VmName
        vm_ip = $VmIp
        xpra_port = $Port
        xpra_password_file = $PasswordFile
        updated_at_utc = (Get-Date).ToUniversalTime().ToString('o')
    }
    $path = Join-Path $dir 'connection.json'
    Write-Utf8NoBom $path ($obj | ConvertTo-Json -Depth 5)
    return $path
}

function New-MaxShortcut([string]$ProjectRoot, [string]$ConnectionFilePath) {
    $desktop = [Environment]::GetFolderPath('Desktop')
    $shortcutPath = Join-Path $desktop 'MAX Messenger.lnk'

    $xpra = Get-XpraPath
    if (-not $xpra) {
        throw 'Xpra client not found. Cannot create shortcut.'
    }

    $xpraDir = Split-Path $xpra
    $xpraGui = Join-Path $xpraDir 'xpra.exe'
    $xpraTarget = if (Test-Path $xpraGui) { $xpraGui } else { $xpra }

    # VBS launcher waits for xpra TCP port before attach — avoids both the
    # fail-on-fresh-boot race and the PowerShell console flash on Win11.
    $launcher = Join-Path $PSScriptRoot 'launch-max.vbs'
    $args = ('"{0}" "{1}" "{2}"' -f $launcher, $ConnectionFilePath, $xpraTarget)

    $shell = New-Object -ComObject WScript.Shell
    $shortcut = $shell.CreateShortcut($shortcutPath)
    $shortcut.TargetPath = 'wscript.exe'
    $shortcut.Arguments = $args
    $shortcut.IconLocation = $xpraTarget
    $shortcut.WorkingDirectory = $ProjectRoot
    $shortcut.Description = 'Open MAX through the isolated VM'
    $shortcut.Save()
    return $shortcutPath
}

function Invoke-Preflight([string]$NetAdapterName, [string]$StatePath, [string]$BaseImageFullPath, [int]$MemoryStartupGB) {
    $results = New-Object 'System.Collections.Generic.List[object]'
    $computer = Get-ComputerInfo
    $processor = Get-CimInstance Win32_Processor | Select-Object -First 1

    if (Test-Admin) {
        Add-PreflightResult $results 'Admin rights' 'PASS' 'PowerShell is elevated.'
    } else {
        Add-PreflightResult $results 'Admin rights' 'FAIL' 'Run from an elevated PowerShell window.'
    }

    $edition = [string]$computer.OsName
    if ($edition -match 'Pro|Enterprise|Education') {
        Add-PreflightResult $results 'Windows edition' 'PASS' $edition
    } else {
        Add-PreflightResult $results 'Windows edition' 'FAIL' ("{0} usually does not support full Hyper-V." -f $edition)
    }

    foreach ($name in @('ssh','ssh-keygen','scp','curl.exe','winget')) {
        $src = Get-CommandSourceOrNull $name
        if ($src) {
            Add-PreflightResult $results ("Command $name") 'PASS' $src
        } else {
            Add-PreflightResult $results ("Command $name") 'FAIL' 'Command not found.'
        }
    }

    $xpraPath = Get-XpraPath
    if ($xpraPath) {
        Add-PreflightResult $results 'Xpra client' 'PASS' $xpraPath
    } else {
        Add-PreflightResult $results 'Xpra client' 'WARN' 'Not installed yet. install.ps1 can install it automatically through winget.'
    }

    if (Test-Path $BaseImageFullPath) {
        Add-PreflightResult $results 'Seed base image' 'PASS' $BaseImageFullPath
    } else {
        Add-PreflightResult $results 'Seed base image' 'FAIL' ('Base VHDX not found: {0}. Run build-base-image in the seed repo first.' -f $BaseImageFullPath)
    }

    $seedRepoPath = Get-SeedRepoPath
    Add-PreflightResult $results 'Seed repo' 'PASS' $seedRepoPath

    if (Get-Command Get-VM -ErrorAction SilentlyContinue) {
        Add-PreflightResult $results 'Hyper-V PowerShell' 'PASS' 'Hyper-V PowerShell cmdlets are available.'
    } else {
        Add-PreflightResult $results 'Hyper-V PowerShell' 'FAIL' 'Hyper-V PowerShell cmdlets are missing.'
    }

    $featureState = Get-HyperVFeatureState
    if ($featureState -eq 1) {
        Add-PreflightResult $results 'Hyper-V feature' 'PASS' 'Microsoft-Hyper-V-All is enabled.'
    } elseif ($featureState -eq 2) {
        Add-PreflightResult $results 'Hyper-V feature' 'WARN' 'Hyper-V feature is disabled but can likely be enabled.'
    } else {
        Add-PreflightResult $results 'Hyper-V feature' 'WARN' 'Could not determine Hyper-V feature state.'
    }

    if ($computer.HyperVisorPresent) {
        Add-PreflightResult $results 'Hypervisor present' 'PASS' 'A hypervisor is already running.'
    } else {
        Add-PreflightResult $results 'Hypervisor present' 'WARN' 'Hypervisor is not active right now.'
    }

    if ($processor.VirtualizationFirmwareEnabled) {
        Add-PreflightResult $results 'Firmware virtualization' 'PASS' 'CPU virtualization is enabled in firmware.'
    } else {
        Add-PreflightResult $results 'Firmware virtualization' 'FAIL' 'CPU virtualization appears to be disabled in BIOS/UEFI.'
    }

    if ($processor.SecondLevelAddressTranslationExtensions -or $computer.HyperVisorPresent) {
        Add-PreflightResult $results 'SLAT support' 'PASS' 'Second Level Address Translation is available.'
    } else {
        Add-PreflightResult $results 'SLAT support' 'FAIL' 'SLAT support is required for Hyper-V.'
    }

    if ($processor.VMMonitorModeExtensions -or $computer.HyperVisorPresent) {
        Add-PreflightResult $results 'VM monitor extensions' 'PASS' 'Hardware virtualization extensions are available.'
    } else {
        Add-PreflightResult $results 'VM monitor extensions' 'FAIL' 'VM monitor extensions are required.'
    }

    $physNic = Get-NetAdapter -Name $NetAdapterName -ErrorAction SilentlyContinue
    if ($physNic -and $physNic.Status -eq 'Up') {
        Add-PreflightResult $results 'Physical NIC' 'PASS' ("Adapter '$NetAdapterName' is Up.")
    } elseif ($physNic) {
        Add-PreflightResult $results 'Physical NIC' 'FAIL' ("Adapter '$NetAdapterName' status is '$($physNic.Status)'.")
    } else {
        $avail = Get-NetAdapter -Physical -ErrorAction SilentlyContinue | Select-Object -ExpandProperty Name
        $hint = if ($avail) { ' Available: ' + ($avail -join ', ') } else { '' }
        Add-PreflightResult $results 'Physical NIC' 'FAIL' ("Adapter '$NetAdapterName' not found.$hint")
    }

    foreach ($dir in @($StatePath)) {
        try {
            New-Item -ItemType Directory -Force -Path $dir | Out-Null
            $probe = Join-Path $dir '.write-test.tmp'
            Set-Content -Path $probe -Value 'ok' -NoNewline
            Remove-Item -Force $probe
            Add-PreflightResult $results ("Writable path $dir") 'PASS' 'Directory is writable.'
        } catch {
            Add-PreflightResult $results ("Writable path $dir") 'FAIL' 'Directory is not writable.'
        }
    }

    try {
        $driveRoot = [System.IO.Path]::GetPathRoot((Resolve-Path $StatePath).Path)
        $drive = Get-PSDrive -Name ($driveRoot.TrimEnd('\').TrimEnd(':')) -ErrorAction SilentlyContinue
        if ($drive) {
            $freeGb = [math]::Round($drive.Free / 1GB, 1)
            if ($freeGb -ge 15) {
                Add-PreflightResult $results 'Free disk space' 'PASS' ("About {0} GB free on {1}." -f $freeGb, $driveRoot)
            } else {
                Add-PreflightResult $results 'Free disk space' 'WARN' ("Only about {0} GB free on {1}." -f $freeGb, $driveRoot)
            }
        }
    } catch {}

    try {
        $memGb = [math]::Round((Get-CimInstance Win32_ComputerSystem).TotalPhysicalMemory / 1GB, 1)
        if ($memGb -ge ($MemoryStartupGB + 2)) {
            Add-PreflightResult $results 'Host memory' 'PASS' ("Host RAM: {0} GB." -f $memGb)
        } else {
            Add-PreflightResult $results 'Host memory' 'WARN' ("Host RAM is only {0} GB; requested VM memory is {1} GB." -f $memGb, $MemoryStartupGB)
        }
    } catch {
        Add-PreflightResult $results 'Host memory' 'WARN' 'Could not determine host RAM.'
    }

    return $results
}

# --- Main flow ---

if (-not (Test-Admin)) {
    throw 'Run this script from an elevated PowerShell window.'
}

$ProjectRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$StatePath = Join-Path $ProjectRoot $StateDir
$SecretsPath = Join-Path $ProjectRoot $SecretsDir

# Resolve base image: explicit param > seed artifacts
if ($BaseImagePath) {
    $BaseImageFullPath = [System.IO.Path]::GetFullPath((Join-Path $ProjectRoot $BaseImagePath))
} else {
    $seedImage = Join-Path (Get-SeedRepoPath) 'artifacts\seed-ubuntu-base.vhdx'
    $BaseImageFullPath = $seedImage
}

$GeneratedPath = Join-Path $PSScriptRoot 'generated'
$GeneratedVmPath = Join-Path $GeneratedPath $VmName
New-Item -ItemType Directory -Force -Path $StatePath, $SecretsPath, $GeneratedPath, $GeneratedVmPath | Out-Null

Write-Step 'Running preflight'
$preflight = Invoke-Preflight $NetAdapterName $StatePath $BaseImageFullPath $MemoryStartupGB
Show-PreflightReport $preflight
$preflightFailures = @($preflight | Where-Object { $_.Status -eq 'FAIL' })
if ($preflightFailures.Count -gt 0) {
    throw 'Preflight failed. Fix the reported items and run the script again.'
}
if ($PreflightOnly) {
    Write-Host ''
    Write-Host 'Preflight completed. No VM changes were made because -PreflightOnly was used.'
    exit 0
}

$script:VmStarted = $false

try {
    # Prepare xpra password for the config disk
    $XpraPasswordPath = Join-Path $SecretsPath "$VmName-xpra-password.txt"
    if (-not (Test-Path $XpraPasswordPath)) {
        Set-Content -Path $XpraPasswordPath -Value (New-RandomSecret)
    }
    $XpraPassword = (Get-Content $XpraPasswordPath -Raw).Trim()

    # Create the VM via seed (handles SSH key, base image, config disk, network, boot, SSH wait)
    $seedResult = New-SeedVm `
        -VmName $VmName `
        -AdminUser $AdminUser `
        -NetAdapterName $NetAdapterName `
        -BaseImagePath $BaseImageFullPath `
        -SwitchName $SwitchName `
        -MgmtSwitchName $MgmtSwitchName `
        -MgmtHostIp $MgmtHostIp `
        -MgmtVmIp $MgmtVmIp `
        -MgmtPrefixLength $MgmtPrefixLength `
        -StateDir $StatePath `
        -SecretsDir $SecretsPath `
        -MemoryStartupGB $MemoryStartupGB `
        -ProcessorCount $ProcessorCount `
        -ExtraConfigFiles @{
            'xpra-password.txt' = ($XpraPassword.Trim() + "`n")
        } `
        -ForceRecreate:$ForceRecreate

    $script:VmStarted = $true
    $VmIp = $seedResult.VmIp
    $SshKeyPath = $seedResult.SshKeyPath

    # --- MAX-specific provisioning (everything below is consumer code) ---

    Write-Step 'Uploading guest scripts'
    Invoke-Ssh $VmIp $AdminUser $SshKeyPath 'mkdir -p ~/max-bootstrap'
    Copy-ToGuestAndNormalize (Join-Path $ProjectRoot 'vm') $VmIp $AdminUser $SshKeyPath '~/max-bootstrap'

    Write-Step 'Running guest provisioning'
    Invoke-Ssh $VmIp $AdminUser $SshKeyPath "sudo ~/max-bootstrap/vm/provision.sh"

    Write-Step 'Applying guest MAX config'
    $GuestEnvPath = Join-Path $GeneratedVmPath 'max-box.env'
    $GuestEnvText = New-GuestEnvText (Join-Path $ProjectRoot 'vm\max-box.env.example') $NetworkMode $XpraPassword
    Write-Utf8NoBom $GuestEnvPath $GuestEnvText
    Copy-ToGuest $GuestEnvPath $VmIp $AdminUser $SshKeyPath '~/max-bootstrap/max-box.env'
    Invoke-Ssh $VmIp $AdminUser $SshKeyPath "sudo install -m 0600 ~/max-bootstrap/max-box.env /etc/max-box/max-box.env && sudo systemctl enable --now max-box.service && sudo systemctl is-active max-box.service"

    Write-Step 'Enabling dynamic memory'
    # Seed configures static memory; switch to dynamic (startup/min/max) for lower host footprint.
    # Requires VM off — stop, reconfigure, start. MAX auto-launches via max-box.service.
    Stop-VM -Name $VmName -Force | Out-Null
    Set-VMMemory -VMName $VmName `
        -DynamicMemoryEnabled $true `
        -StartupBytes  ([Int64]$MemoryStartupGB * 1GB) `
        -MinimumBytes  ([Int64]$MemoryMinimumGB * 1GB) `
        -MaximumBytes  ([Int64]$MemoryMaximumGB * 1GB) | Out-Null
    Start-VM -Name $VmName | Out-Null
    Wait-ForSsh $VmIp $AdminUser $SshKeyPath 180

    Write-Step 'Installing Windows Xpra client'
    $xpraPath = Ensure-XpraClient -AutoInstall:$AutoInstallDependencies

    Write-Step 'Creating MAX launcher'
    $connectionFile = Save-ConnectionMetadata $StatePath $VmName $VmIp $XpraPasswordPath 14500
    $shortcutPath = New-MaxShortcut $ProjectRoot $connectionFile

    Write-Step 'Bootstrap complete (VM is running)'
    Write-Host "VM name: $VmName"
    Write-Host "Management IP: $VmIp"
    Write-Host "SSH user: $AdminUser"
    Write-Host "SSH key: $SshKeyPath"
    Write-Host "Management switch: $MgmtSwitchName"
    Write-Host "Config disk: $($seedResult.ConfigVhdxPath)"
    Write-Host "Base image: $BaseImageFullPath"
    Write-Host "xpra password file: $XpraPasswordPath"
    Write-Host "xpra client: $xpraPath"
    Write-Host "Desktop shortcut: $shortcutPath"
    Write-Host "Network mode: $NetworkMode"
    Write-Host ''
    Write-Host 'Next: Double-click the desktop shortcut "MAX Messenger".'
} catch {
    Write-Host ''
    Write-Host "Bootstrap failed: $_"
    if ($script:VmStarted) {
        Write-Host 'The VM was started but bootstrap did not complete. The VM is still running.'
        Write-Host 'You can inspect it manually or re-run the installer.'
    }
    throw
}
