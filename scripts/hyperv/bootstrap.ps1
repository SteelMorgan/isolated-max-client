[CmdletBinding()]
param(
    [string]$VmName = 'max-box',
    [string]$AdminUser = 'max',
    [Parameter(Mandatory=$true)]
    [string]$NetAdapterName,
    [string]$SwitchName = 'onec-external',
    [string]$MgmtSwitchName = 'onec-mgmt',
    [string]$MgmtHostIp = '192.168.251.1',
    [string]$MgmtVmIp = '192.168.251.2',
    [int]$MgmtPrefixLength = 24,
    [string]$StateDir = '.\state',
    [string]$SecretsDir = '.\secrets',
    [string]$BaseImagePath = '.\artifacts\max-ubuntu-base.vhdx',
    [int]$MemoryStartupGB = 4,
    [int]$ProcessorCount = 2,
    [ValidateSet('learn', 'enforce')]
    [string]$NetworkMode = 'learn',
    [switch]$ForceRecreate,
    [switch]$PreflightOnly,
    [switch]$AutoInstallDependencies
)

. (Join-Path $PSScriptRoot 'common.ps1')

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

function Sync-BaseImageVhdx([string]$SourcePath, [string]$DestinationPath, [string]$MetadataPath, [switch]$Force) {
    $sourceHash = Get-FileSha256 $SourcePath
    $needsCopy = $Force.IsPresent -or -not (Test-Path $DestinationPath)

    if (-not $needsCopy -and (Test-Path $MetadataPath)) {
        try {
            $meta = Get-Content $MetadataPath -Raw | ConvertFrom-Json
            if ($meta.source_sha256 -ne $sourceHash) { $needsCopy = $true }
        } catch {
            $needsCopy = $true
        }
    }

    if (-not $needsCopy) { return }

    New-Item -ItemType Directory -Force -Path ([System.IO.Path]::GetDirectoryName($DestinationPath)) | Out-Null
    Copy-Item -LiteralPath $SourcePath -Destination $DestinationPath -Force

    $metaObj = [ordered]@{
        built_at_utc = (Get-Date).ToUniversalTime().ToString('o')
        source_file = [System.IO.Path]::GetFullPath($SourcePath)
        source_sha256 = $sourceHash
        output_file = [System.IO.Path]::GetFullPath($DestinationPath)
    }
    Write-Utf8NoBom $MetadataPath ($metaObj | ConvertTo-Json -Depth 5)
}

function New-MaxConfigVhdx([string]$OutVhdxPath, [string]$MetadataPath, [string]$AdminUser, [string]$Hostname, [string]$PublicKey, [string]$XpraPassword, [string]$NetworkMode, [string]$MgmtIp, [int]$MgmtPrefixLength, [string]$MgmtMac, [switch]$Force) {
    $envText = @(
        "MAX_ADMIN_USER=$AdminUser"
        "MAX_HOSTNAME=$Hostname"
        "MAX_NETWORK_MODE=$NetworkMode"
        "MAX_MGMT_IP=$MgmtIp"
        "MAX_MGMT_PREFIX=$MgmtPrefixLength"
        "MAX_MGMT_MAC=$MgmtMac"
    ) -join "`n"
    $signature = Get-StringSha256 ($envText + "`n---`n" + $PublicKey + "`n---`n" + $XpraPassword)

    $needsBuild = $Force.IsPresent -or -not (Test-Path $OutVhdxPath)
    if (-not $needsBuild -and (Test-Path $MetadataPath)) {
        try {
            $meta = Get-Content $MetadataPath -Raw | ConvertFrom-Json
            if ($meta.signature_sha256 -ne $signature) { $needsBuild = $true }
        } catch {
            $needsBuild = $true
        }
    }

    if (-not $needsBuild) { return }

    $cfgDir = Join-Path ([System.IO.Path]::GetDirectoryName($OutVhdxPath)) 'maxcfg'
    if (Test-Path $cfgDir) { Remove-Item -Recurse -Force $cfgDir }
    New-Item -ItemType Directory -Force -Path $cfgDir | Out-Null

    Write-Utf8NoBom (Join-Path $cfgDir 'firstboot.env') ($envText + "`n")
    Write-Utf8NoBom (Join-Path $cfgDir 'authorized_keys') ($PublicKey.Trim() + "`n")
    Write-Utf8NoBom (Join-Path $cfgDir 'xpra-password.txt') ($XpraPassword.Trim() + "`n")

    if (Test-Path $OutVhdxPath) { Remove-Item -Force $OutVhdxPath }
    New-VHD -Path $OutVhdxPath -SizeBytes 64MB -Dynamic | Out-Null
    $disk = Mount-VHD -Path $OutVhdxPath -PassThru
    try {
        $diskNum = $disk.DiskNumber
        Initialize-Disk -Number $diskNum -PartitionStyle MBR -ErrorAction Stop | Out-Null
        $part = New-Partition -DiskNumber $diskNum -UseMaximumSize
        $mountPath = Join-Path $cfgDir 'mnt'
        New-Item -ItemType Directory -Force -Path $mountPath | Out-Null
        Add-PartitionAccessPath -DiskNumber $diskNum -PartitionNumber $part.PartitionNumber -AccessPath $mountPath | Out-Null
        Format-Volume -Partition $part -FileSystem FAT32 -NewFileSystemLabel 'MAXCFG' -Confirm:$false | Out-Null
        Start-Sleep -Seconds 1
        # Write files with explicit flush to disk (prevents data loss on dismount)
        foreach ($f in @('firstboot.env','authorized_keys','xpra-password.txt')) {
            $src = Join-Path $cfgDir $f
            $dst = Join-Path $mountPath $f
            $bytes = [System.IO.File]::ReadAllBytes($src)
            $fs = [System.IO.FileStream]::new($dst, [System.IO.FileMode]::Create, [System.IO.FileAccess]::Write, [System.IO.FileShare]::None)
            $fs.Write($bytes, 0, $bytes.Length)
            $fs.Flush($true)
            $fs.Close()
        }
        Start-Sleep -Seconds 1
        # Verify all files landed
        foreach ($f in @('firstboot.env','authorized_keys','xpra-password.txt')) {
            $p = Join-Path $mountPath $f
            $sz = (Get-Item $p -ErrorAction SilentlyContinue).Length
            if (-not $sz -or $sz -eq 0) {
                throw "MAXCFG verification failed: $f missing or empty"
            }
            Write-Host ('  MAXCFG: {0} ({1} bytes)' -f $f, $sz)
        }
        Remove-PartitionAccessPath -DiskNumber $diskNum -PartitionNumber $part.PartitionNumber -AccessPath $mountPath -ErrorAction SilentlyContinue | Out-Null
    } finally {
        Dismount-VHD -Path $OutVhdxPath -ErrorAction SilentlyContinue | Out-Null
    }

    $metaObj = [ordered]@{
        built_at_utc = (Get-Date).ToUniversalTime().ToString('o')
        output_file = [System.IO.Path]::GetFullPath($OutVhdxPath)
        signature_sha256 = $signature
    }
    Write-Utf8NoBom $MetadataPath ($metaObj | ConvertTo-Json -Depth 5)
}

function Remove-ExistingVm([string]$VmName, [string]$VmDir) {
    $vm = Get-VM -Name $VmName -ErrorAction SilentlyContinue
    if ($vm) {
        if ($vm.State -ne 'Off') {
            Stop-VM -Name $VmName -Force -TurnOff | Out-Null
        }
        Remove-VM -Name $VmName -Force | Out-Null
    }
    if (Test-Path $VmDir) {
        Remove-Item -Recurse -Force $VmDir
    }
}

function Ensure-VmDiskAttached([string]$VmName, [string]$DiskPath) {
    $attached = Get-VMHardDiskDrive -VMName $VmName -ErrorAction SilentlyContinue | Where-Object { $_.Path -eq $DiskPath } | Select-Object -First 1
    if (-not $attached) {
        Add-VMHardDiskDrive -VMName $VmName -Path $DiskPath | Out-Null
    }
}

function Set-LinuxVmFirmware([string]$VmName, [string]$PreferredDiskPath) {
    if (-not (Get-Command Set-VMFirmware -ErrorAction SilentlyContinue)) { return }

    $vm = Get-VM -Name $VmName -ErrorAction SilentlyContinue
    if (-not $vm) { return }
    if ($vm.State -ne 'Off') {
        Stop-VM -Name $VmName -Force -TurnOff | Out-Null
    }

    $bootDisk = Get-VMHardDiskDrive -VMName $VmName -ErrorAction SilentlyContinue | Where-Object { $_.Path -eq $PreferredDiskPath } | Select-Object -First 1
    if (-not $bootDisk) {
        $bootDisk = Get-VMHardDiskDrive -VMName $VmName -ErrorAction SilentlyContinue | Select-Object -First 1
    }

    try {
        if ($bootDisk) {
            Set-VMFirmware -VMName $VmName -EnableSecureBoot On -SecureBootTemplate 'MicrosoftUEFICertificateAuthority' -FirstBootDevice $bootDisk | Out-Null
        } else {
            Set-VMFirmware -VMName $VmName -EnableSecureBoot On -SecureBootTemplate 'MicrosoftUEFICertificateAuthority' | Out-Null
        }
    } catch {
        Write-Host 'Could not apply Linux Secure Boot template. Secure Boot will be disabled for this VM.'
        if ($bootDisk) {
            Set-VMFirmware -VMName $VmName -EnableSecureBoot Off -FirstBootDevice $bootDisk | Out-Null
        } else {
            Set-VMFirmware -VMName $VmName -EnableSecureBoot Off | Out-Null
        }
    }
}

function Set-LinuxVmMemory([string]$VmName, [Int64]$MemoryStartupBytes) {
    if (-not (Get-Command Set-VMMemory -ErrorAction SilentlyContinue)) { return }
    Set-VMMemory -VMName $VmName -DynamicMemoryEnabled $false -StartupBytes $MemoryStartupBytes | Out-Null
}

function Get-VmIpv4Addresses([string]$VmName) {
    $ips = @()
    try {
        $ips = @(Get-VMNetworkAdapter -VMName $VmName -ErrorAction SilentlyContinue | Select-Object -ExpandProperty IPAddresses)
    } catch {}
    return @($ips | Where-Object { $_ -match '^(?:\d{1,3}\.){3}\d{1,3}$' -and $_ -ne '0.0.0.0' })
}

function Show-VmNetworkDiagnostics([string]$VmName, [string]$SwitchName) {
    Write-Host ''
    Write-Host 'VM network diagnostic summary:'
    try {
        $vm = Get-VM -Name $VmName -ErrorAction SilentlyContinue
        if ($vm) { Write-Host ('- VM state: {0}' -f $vm.State) }
    } catch {}
    Write-Host ('- Hyper-V switch: {0}' -f $SwitchName)
    try {
        $adapters = Get-VMNetworkAdapter -VMName $VmName -ErrorAction SilentlyContinue
        if (-not $adapters) {
            Write-Host '- VM network adapters: none reported by Hyper-V'
        } else {
            foreach ($adapter in $adapters) {
                $ips = @($adapter.IPAddresses | Where-Object { $_ })
                $ipText = if ($ips.Count -gt 0) { $ips -join ', ' } else { 'none' }
                Write-Host ('- Adapter {0}: switch={1}; mac={2}; status={3}; ip={4}' -f $adapter.Name, $adapter.SwitchName, $adapter.MacAddress, $adapter.Status, $ipText)
            }
        }
    } catch {}
    Write-Host '- If the VM console shows localhost login and there is no IPv4 here, the guest likely booted but did not finish first-boot network setup.'
}

function Show-SshFailureDiagnostics([string]$VmName, [string]$VmIp, [string]$ConfigVhdxPath) {
    Write-Host ''
    Write-Host 'SSH did not become available. Diagnostic summary:'
    try {
        $vm = Get-VM -Name $VmName -ErrorAction SilentlyContinue
        if ($vm) { Write-Host ('- VM state: {0}' -f $vm.State) }
    } catch {}
    try {
        $ips = Get-VmIpv4Addresses $VmName
        if ($ips.Count -gt 0) {
            Write-Host ('- Reported IPv4: {0}' -f ($ips -join ', '))
        } else {
            Write-Host '- Reported IPv4: none'
        }
    } catch {}
    try {
        $fw = Get-VMFirmware -VMName $VmName -ErrorAction SilentlyContinue
        if ($fw) { Write-Host ('- Secure Boot: {0}; Template: {1}' -f $fw.SecureBoot, $fw.SecureBootTemplate) }
    } catch {}
    Write-Host ('- Config disk: {0}' -f $ConfigVhdxPath)
    Write-Host '- If the VM console shows localhost login instead of max-box, the base image first-boot service likely did not apply the MAXCFG disk.'
}

function Wait-ForVmIp([string]$VmName, [int]$TimeoutSeconds = 180) {
    $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
    do {
        $ips = Get-VmIpv4Addresses $VmName
        if ($ips.Count -gt 0) { return $ips[0] }
        Start-Sleep -Seconds 5
    } while ((Get-Date) -lt $deadline)
    throw "Timed out waiting for Hyper-V to report an IPv4 address for VM $VmName."
}

function Wait-ForSsh([string]$RemoteHost, [string]$User, [string]$IdentityFile, [int]$TimeoutSeconds = 180) {
    $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
    $sshArgs = Get-SshOptions $IdentityFile
    $sshArgs += @(("{0}@{1}" -f $User, $RemoteHost), 'echo ready')
    $prevEAP = $ErrorActionPreference
    do {
        $ErrorActionPreference = 'Continue'
        & ssh @sshArgs *> $null
        $ec = $LASTEXITCODE
        $ErrorActionPreference = $prevEAP
        if ($ec -eq 0) { return }
        Start-Sleep -Seconds 5
    } while ((Get-Date) -lt $deadline)
    throw "Timed out waiting for SSH on $User@$RemoteHost"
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

    $conn = Get-Content $ConnectionFilePath -Raw | ConvertFrom-Json
    $xpra = Get-XpraPath
    if (-not $xpra) {
        throw 'Xpra client not found. Cannot create shortcut.'
    }

    # Prefer xpra.exe (GUI, no console window) over xpra_cmd.exe (console)
    $xpraDir = Split-Path $xpra
    $xpraGui = Join-Path $xpraDir 'xpra.exe'
    $target = if (Test-Path $xpraGui) { $xpraGui } else { $xpra }
    $pwdFile = [System.IO.Path]::GetFullPath($conn.xpra_password_file)
    $args = "attach tcp://$($conn.vm_ip):$($conn.xpra_port)/ --password-file=`"$pwdFile`""

    $shell = New-Object -ComObject WScript.Shell
    $shortcut = $shell.CreateShortcut($shortcutPath)
    $shortcut.TargetPath = $target
    $shortcut.Arguments = $args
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
        Add-PreflightResult $results 'Patched base image' 'PASS' $BaseImageFullPath
    } else {
        Add-PreflightResult $results 'Patched base image' 'FAIL' ('Base VHDX not found: {0}' -f $BaseImageFullPath)
    }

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

    foreach ($dir in @($StatePath, [System.IO.Path]::GetDirectoryName($BaseImageFullPath))) {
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

if (-not (Test-Admin)) {
    throw 'Run this script from an elevated PowerShell window.'
}

$ProjectRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$StatePath = Join-Path $ProjectRoot $StateDir
$SecretsPath = Join-Path $ProjectRoot $SecretsDir
$BaseImageFullPath = [System.IO.Path]::GetFullPath((Join-Path $ProjectRoot $BaseImagePath))
$VmRoot = Join-Path $StatePath 'vms'
$VmDir = Join-Path $VmRoot $VmName
$OsVhdxPath = Join-Path $VmDir "$VmName-os.vhdx"
$OsVhdxMetaPath = Join-Path $VmDir "$VmName-os.vhdx.json"
$ConfigVhdxPath = Join-Path $VmDir "$VmName-config.vhdx"
$ConfigVhdxMetaPath = Join-Path $VmDir "$VmName-config.vhdx.json"
$GeneratedPath = Join-Path $PSScriptRoot 'generated'
$GeneratedVmPath = Join-Path $GeneratedPath $VmName

New-Item -ItemType Directory -Force -Path $StatePath, $SecretsPath, $VmRoot, $GeneratedPath, $GeneratedVmPath | Out-Null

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
    Write-Step 'Preparing SSH key'
    $keypair = Ensure-RepoSshKeypair $SecretsPath $VmName
    $PublicKey = (Get-Content $keypair.PublicKeyPath -Raw).Trim()

    Write-Step 'Preparing local secrets'
    $XpraPasswordPath = Join-Path $SecretsPath "$VmName-xpra-password.txt"
    if (-not (Test-Path $XpraPasswordPath)) {
        Set-Content -Path $XpraPasswordPath -Value (New-RandomSecret)
    }
    $XpraPassword = (Get-Content $XpraPasswordPath -Raw).Trim()
    $memoryBytes = [Int64]$MemoryStartupGB * 1GB

    if ($ForceRecreate) {
        Write-Step 'Removing existing VM and local VM artifacts'
        Remove-ExistingVm $VmName $VmDir
    }

    Write-Step 'Preparing patched base image'
    Sync-BaseImageVhdx $BaseImageFullPath $OsVhdxPath $OsVhdxMetaPath -Force:$ForceRecreate

    Write-Step 'Building MAX config disk'
    $LanMac = Get-DeterministicMac ("{0}|lan|{1}" -f $VmName, $SwitchName)
    $MgmtMac = Get-DeterministicMac ("{0}|mgmt|{1}" -f $VmName, $MgmtSwitchName)
    $MgmtMacColon = ($MgmtMac -replace '(.{2})(?!$)','$1:').ToLowerInvariant()
    New-MaxConfigVhdx $ConfigVhdxPath $ConfigVhdxMetaPath $AdminUser $VmName $PublicKey $XpraPassword $NetworkMode $MgmtVmIp $MgmtPrefixLength $MgmtMacColon -Force:$ForceRecreate

    Write-Step 'Preparing network switches'
    $SwitchName = Ensure-ExternalSwitch $SwitchName $NetAdapterName
    Ensure-InternalSwitch $MgmtSwitchName $MgmtHostIp $MgmtPrefixLength

    $vm = Get-VM -Name $VmName -ErrorAction SilentlyContinue
    if (-not $vm) {
        Write-Step 'Creating Hyper-V VM'
        New-Item -ItemType Directory -Force -Path $VmDir | Out-Null
        New-VM -Name $VmName -Generation 2 -MemoryStartupBytes $memoryBytes -VHDPath $OsVhdxPath -SwitchName $SwitchName -Path $VmDir | Out-Null
        if (Get-Command Set-VMProcessor -ErrorAction SilentlyContinue) {
            Set-VMProcessor -VMName $VmName -Count $ProcessorCount | Out-Null
        }
        if (Get-Command Set-VM -ErrorAction SilentlyContinue) {
            Set-VM -VMName $VmName -AutomaticCheckpointsEnabled $false -CheckpointType Disabled -AutomaticStartAction Nothing -AutomaticStopAction ShutDown | Out-Null
        }
        Add-VMNetworkAdapter -VMName $VmName -SwitchName $MgmtSwitchName -Name 'mgmt' | Out-Null
        Ensure-VmDiskAttached $VmName $ConfigVhdxPath
    } else {
        Write-Step 'Reusing existing VM'
        $mgmtAdapter = Get-VMNetworkAdapter -VMName $VmName -Name 'mgmt' -ErrorAction SilentlyContinue
        if (-not $mgmtAdapter) {
            if ($vm.State -ne 'Off') { Stop-VM -Name $VmName -Force -TurnOff | Out-Null }
            Add-VMNetworkAdapter -VMName $VmName -SwitchName $MgmtSwitchName -Name 'mgmt' | Out-Null
        }
        Ensure-VmDiskAttached $VmName $ConfigVhdxPath
    }

    try {
        Get-VMNetworkAdapter -VMName $VmName | Where-Object { $_.Name -ne 'mgmt' } | Set-VMNetworkAdapter -StaticMacAddress $LanMac | Out-Null
    } catch {}
    try {
        Set-VMNetworkAdapter -VMName $VmName -Name 'mgmt' -StaticMacAddress $MgmtMac | Out-Null
    } catch {}

    Set-LinuxVmFirmware $VmName $OsVhdxPath
    Set-LinuxVmMemory $VmName $memoryBytes

    Write-Step 'Starting VM'
    $vm = Get-VM -Name $VmName -ErrorAction Stop
    if ($vm.State -ne 'Running') {
        Start-VM -Name $VmName | Out-Null
    }
    $script:VmStarted = $true

    $VmIp = $MgmtVmIp
    Write-Host "Management IP: $VmIp"

    Write-Step 'Waiting for SSH'
    try {
        Wait-ForSsh $VmIp $AdminUser $keypair.PrivateKeyPath 180
    } catch {
        Show-SshFailureDiagnostics $VmName $VmIp $ConfigVhdxPath
        throw
    }

    Write-Step 'Uploading guest scripts'
    Invoke-Ssh $VmIp $AdminUser $keypair.PrivateKeyPath 'mkdir -p ~/max-bootstrap'
    Copy-ToGuestAndNormalize (Join-Path $ProjectRoot 'vm') $VmIp $AdminUser $keypair.PrivateKeyPath '~/max-bootstrap'

    Write-Step 'Running guest provisioning'
    Invoke-Ssh $VmIp $AdminUser $keypair.PrivateKeyPath "sudo ~/max-bootstrap/vm/provision.sh"

    Write-Step 'Applying guest MAX config'
    $GuestEnvPath = Join-Path $GeneratedVmPath 'max-box.env'
    $GuestEnvText = New-GuestEnvText (Join-Path $ProjectRoot 'vm\max-box.env.example') $NetworkMode $XpraPassword
    Write-Utf8NoBom $GuestEnvPath $GuestEnvText
    Copy-ToGuest $GuestEnvPath $VmIp $AdminUser $keypair.PrivateKeyPath '~/max-bootstrap/max-box.env'
    Invoke-Ssh $VmIp $AdminUser $keypair.PrivateKeyPath "sudo install -m 0600 ~/max-bootstrap/max-box.env /etc/max-box/max-box.env && sudo systemctl enable --now max-box.service && sudo systemctl is-active max-box.service"

    Write-Step 'Installing Windows Xpra client'
    $xpraPath = Ensure-XpraClient -AutoInstall:$AutoInstallDependencies

    Write-Step 'Creating MAX launcher'
    $connectionFile = Save-ConnectionMetadata $StatePath $VmName $VmIp $XpraPasswordPath 14500
    $shortcutPath = New-MaxShortcut $ProjectRoot $connectionFile

    Write-Step 'Shutting down VM to save resources'
    Stop-VM -Name $VmName -Force -ErrorAction SilentlyContinue | Out-Null

    Write-Step 'Bootstrap complete'
    Write-Host "VM name: $VmName"
    Write-Host "Management IP: $VmIp"
    Write-Host "SSH user: $AdminUser"
    Write-Host "SSH key: $($keypair.PrivateKeyPath)"
    Write-Host "Management switch: $MgmtSwitchName"
    Write-Host "Config disk: $ConfigVhdxPath"
    Write-Host "Base image: $BaseImageFullPath"
    Write-Host "xpra password file: $XpraPasswordPath"
    Write-Host "xpra client: $xpraPath"
    Write-Host "Desktop shortcut: $shortcutPath"
    Write-Host "Network mode: $NetworkMode"
    Write-Host ''
    Write-Host 'Next:'
    Write-Host '1. Double-click the desktop shortcut "MAX Messenger".'
    Write-Host '2. The VM will start automatically when you open MAX.'
} catch {
    Write-Host ''
    Write-Host "Bootstrap failed: $_"
    if ($script:VmStarted) {
        Write-Host 'The VM was started but bootstrap did not complete. The VM is still running.'
        Write-Host 'You can inspect it manually or re-run the installer.'
    }
    throw
}
