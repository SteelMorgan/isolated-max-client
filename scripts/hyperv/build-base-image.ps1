[CmdletBinding()]
param(
    [string]$SourceIsoUrl = 'https://releases.ubuntu.com/24.04/ubuntu-24.04.3-live-server-amd64.iso',
    [string]$DownloadsDir = '.\downloads',
    [string]$ArtifactsDir = '.\artifacts',
    [string]$OutputName = 'max-ubuntu-base.vhdx',
    [string]$BuilderTag = 'self-max-client-ubuntu-iso-builder:stable',
    [string]$TempVmName = 'max-box-build',
    [Parameter(Mandatory=$true)]
    [string]$NetAdapterName,
    [string]$SwitchName = 'onec-external',
    [string]$MgmtSwitchName = 'onec-mgmt',
    [string]$MgmtHostIp = '192.168.251.1',
    [string]$MgmtVmIp = '192.168.251.2',
    [int]$MgmtPrefixLength = 24,
    [int]$MemoryStartupGB = 4,
    [int]$OsDiskGB = 32,
    [int]$InstallTimeoutMinutes = 45,
    [switch]$RefreshSource,
    [switch]$RebuildBuilder,
    [switch]$ForceRecreate,
    [switch]$IsoOnly,
    [switch]$HoldOnExit,
    [switch]$ElevatedSession
)

. (Join-Path $PSScriptRoot 'common.ps1')

$script:HadError = $false

function Show-Completion {
    if ($HoldOnExit) {
        Write-Host ''
        if ($script:HadError) {
            Write-Host 'Completed with errors. Review the messages above.' -ForegroundColor Yellow
        } else {
            Write-Host 'Completed. You can close this window.' -ForegroundColor Green
        }
        [void](Read-Host 'Press Enter to close this window')
    }
}

function Ensure-ElevatedIfNeeded {
    if ($IsoOnly -or (Test-Admin)) { return $true }

    $args = @(
        '-NoProfile',
        '-ExecutionPolicy','Bypass',
        '-NoExit',
        '-File',('"{0}"' -f $PSCommandPath),
        '-SourceIsoUrl',('"{0}"' -f $SourceIsoUrl),
        '-DownloadsDir',('"{0}"' -f $DownloadsDir),
        '-ArtifactsDir',('"{0}"' -f $ArtifactsDir),
        '-OutputName',('"{0}"' -f $OutputName),
        '-BuilderTag',('"{0}"' -f $BuilderTag),
        '-TempVmName',('"{0}"' -f $TempVmName),
        '-NetAdapterName',('"{0}"' -f $NetAdapterName),
        '-SwitchName',('"{0}"' -f $SwitchName),
        '-MgmtSwitchName',('"{0}"' -f $MgmtSwitchName),
        '-MgmtHostIp',('"{0}"' -f $MgmtHostIp),
        '-MgmtVmIp',('"{0}"' -f $MgmtVmIp),
        '-MgmtPrefixLength',$MgmtPrefixLength,
        '-MemoryStartupGB',$MemoryStartupGB,
        '-OsDiskGB',$OsDiskGB,
        '-InstallTimeoutMinutes',$InstallTimeoutMinutes,
        '-HoldOnExit',
        '-ElevatedSession'
    )
    if ($RefreshSource) { $args += '-RefreshSource' }
    if ($RebuildBuilder) { $args += '-RebuildBuilder' }
    if ($ForceRecreate) { $args += '-ForceRecreate' }

    Start-Process powershell.exe -Verb RunAs -ArgumentList ($args -join ' ')
    if (-not $ElevatedSession) {
        Write-Host ''
        Write-Host 'An elevated build window was opened. Continue in that window.' -ForegroundColor Yellow
    }
    return $false
}

function Require-Admin {
    if (-not (Test-Admin)) {
        throw 'Run build-base-image.ps1 from an elevated PowerShell window.'
    }
}

function Ensure-FileDownload([string]$Url, [string]$OutFile, [switch]$Refresh) {
    $needsDownload = $Refresh.IsPresent -or -not (Test-Path $OutFile)
    if (-not $needsDownload) { return }
    New-Item -ItemType Directory -Force -Path ([System.IO.Path]::GetDirectoryName($OutFile)) | Out-Null
    if (Test-Path $OutFile) { Remove-Item -Force $OutFile }
    & curl.exe -L --fail --output $OutFile $Url
    if ($LASTEXITCODE -ne 0 -or -not (Test-Path $OutFile)) {
        throw "Failed to download $Url"
    }
}

function Ensure-Docker {
    & docker version --format '{{.Server.Version}}' | Out-Host
    if ($LASTEXITCODE -ne 0) {
        throw 'Docker is not available.'
    }
}

function Ensure-IsoBuilderImage([string]$RepoRoot, [string]$Tag, [switch]$Rebuild) {
    $dockerfile = Join-Path $RepoRoot 'scripts\iso\iso-builder.Dockerfile'
    if (-not (Test-Path $dockerfile)) {
        throw "Missing ISO builder Dockerfile: $dockerfile"
    }

    $inspectOut = [System.IO.Path]::GetTempFileName()
    $inspectErr = [System.IO.Path]::GetTempFileName()
    try {
        $inspect = Start-Process -FilePath 'docker.exe' -ArgumentList @('image','inspect',$Tag) -Wait -NoNewWindow -PassThru -RedirectStandardOutput $inspectOut -RedirectStandardError $inspectErr
        if ($inspect.ExitCode -eq 0 -and -not $Rebuild.IsPresent) {
            return
        }
    } finally {
        Remove-Item -Force $inspectOut,$inspectErr -ErrorAction SilentlyContinue
    }

    $dockerfileRel = 'scripts/iso/iso-builder.Dockerfile'
    $args = @('build','-f',$dockerfileRel,'-t',$Tag,'.')
    if ($Rebuild) { $args = @('build','--no-cache','-f',$dockerfileRel,'-t',$Tag,'.') }
    $build = Start-Process -FilePath 'docker.exe' -ArgumentList $args -WorkingDirectory $RepoRoot -Wait -NoNewWindow -PassThru
    if ($build.ExitCode -ne 0) {
        throw 'Failed to build ISO builder image.'
    }
}

function Get-IsoBuildSignature([string]$RepoRoot, [string]$BaseIsoPath, [hashtable]$Vars) {
    $builderVersion = 1
    $userDataTmpl = Join-Path $RepoRoot 'scripts\cloud-init\autoinstall-user-data.yaml'
    $metaDataTmpl = Join-Path $RepoRoot 'scripts\cloud-init\autoinstall-meta-data.yaml'

    $baseIsoAbs = (Resolve-Path $BaseIsoPath).Path
    $baseIsoInfo = Get-Item $baseIsoAbs
    $ud = Get-Content $userDataTmpl -Raw
    $md = Get-Content $metaDataTmpl -Raw
    $sshKeyText = [string]$Vars['__SSH_PUBLIC_KEY__']

    $sigObj = [ordered]@{
        builder = [ordered]@{ version = $builderVersion }
        base_iso = [ordered]@{
            path = $baseIsoAbs
            length = [int64]$baseIsoInfo.Length
            last_write_utc = $baseIsoInfo.LastWriteTimeUtc.ToString('o')
        }
        templates = [ordered]@{
            autoinstall_user_data_sha256 = (Get-StringSha256 $ud)
            autoinstall_meta_data_sha256 = (Get-StringSha256 $md)
        }
        vars = [ordered]@{
            hostname = $Vars['__HOSTNAME__']
            instance_id = $Vars['__INSTANCE_ID__']
            mac_lan = $Vars['__MAC_LAN__']
            mac_mgmt = $Vars['__MAC_MGMT__']
            mgmt_ip = $Vars['__MGMT_IP__']
            ssh_public_key_sha256 = (Get-StringSha256 $sshKeyText)
        }
    }

    $sigJson = ($sigObj | ConvertTo-Json -Depth 10 -Compress)
    return [ordered]@{
        signature = $sigObj
        signature_json = $sigJson
        signature_sha256 = (Get-StringSha256 $sigJson)
    }
}

function Release-IsoLocks([string]$IsoPath) {
    if (-not (Test-Admin)) { return }
    $resolvedIso = if (Test-Path $IsoPath) { (Resolve-Path $IsoPath).Path } else { [System.IO.Path]::GetFullPath($IsoPath) }

    foreach ($vm in @(Get-VM -ErrorAction SilentlyContinue)) {
        foreach ($dvd in @(Get-VMDvdDrive -VMName $vm.Name -ErrorAction SilentlyContinue)) {
            if ($dvd.Path -and ([System.IO.Path]::GetFullPath($dvd.Path) -eq $resolvedIso)) {
                if ($vm.State -ne 'Off') {
                    Stop-VM -Name $vm.Name -TurnOff -Force -ErrorAction SilentlyContinue | Out-Null
                }
                Set-VMDvdDrive -VMName $vm.Name -ControllerNumber $dvd.ControllerNumber -ControllerLocation $dvd.ControllerLocation -Path $null -ErrorAction SilentlyContinue | Out-Null
            }
        }
    }

    Start-Sleep -Seconds 2
    try {
        if (Test-Path $resolvedIso) {
            $stream = [System.IO.File]::Open($resolvedIso, 'Open', 'ReadWrite', 'None')
            $stream.Close()
        }
    } catch {
        throw "ISO file is still locked: $resolvedIso"
    }
}

function Build-UbuntuAutoinstallIso([string]$RepoRoot, [string]$BaseIsoPath, [string]$OutIsoPath, [string]$BuilderImage, [hashtable]$Vars) {
    $userDataTmpl = Join-Path $RepoRoot 'scripts\cloud-init\autoinstall-user-data.yaml'
    $metaDataTmpl = Join-Path $RepoRoot 'scripts\cloud-init\autoinstall-meta-data.yaml'
    $firstbootScript = Join-Path $RepoRoot 'image-builder\max-debian-base\files\max-firstboot.sh'
    $firstbootService = Join-Path $RepoRoot 'image-builder\max-debian-base\files\max-firstboot.service'
    $postinstallScript = Join-Path $RepoRoot 'image-builder\max-debian-base\files\postinstall.sh'
    foreach ($path in @($userDataTmpl, $metaDataTmpl, $firstbootScript, $firstbootService, $postinstallScript)) {
        if (-not (Test-Path $path)) { throw "Missing autoinstall template: $path" }
    }

    $sig = Get-IsoBuildSignature $RepoRoot $BaseIsoPath $Vars
    $sigHash = $sig.signature_sha256
    $cacheRoot = Join-Path (Split-Path -Parent (Resolve-Path $BaseIsoPath).Path) '_iso-cache'
    New-Item -ItemType Directory -Force -Path $cacheRoot | Out-Null
    $cachedIso = Join-Path $cacheRoot ("ubuntu-autoinstall-{0}.iso" -f $sigHash)
    $cachedMeta = Join-Path $cacheRoot ("ubuntu-autoinstall-{0}.json" -f $sigHash)

    if ((Test-Path $cachedIso) -and (Test-Path $cachedMeta)) {
        try {
            $meta = Get-Content $cachedMeta -Raw | ConvertFrom-Json
            if ($meta.signature_sha256 -eq $sigHash) {
                Copy-Item -Force $cachedIso $OutIsoPath
                return
            }
        } catch {}
    }

    $outDir = [System.IO.Path]::GetDirectoryName($OutIsoPath)
    $workDir = Join-Path $outDir 'iso-work'
    if (Test-Path $workDir) { Remove-DirFast $workDir }
    New-Item -ItemType Directory -Force -Path $outDir, $workDir | Out-Null

    $udRaw = Get-Content $userDataTmpl -Raw
    $mdRaw = Get-Content $metaDataTmpl -Raw
    $udRendered = Render-Template $udRaw $Vars
    $mdRendered = Render-Template $mdRaw $Vars
    $udLines = $udRendered -split "`r?`n"
    $start = 0
    for ($i = 0; $i -lt $udLines.Length; $i++) {
        if ($udLines[$i] -match '^\s*autoinstall\s*:') { $start = $i; break }
    }
    $autoinstallYaml = ($udLines[$start..($udLines.Length - 1)] -join "`n") + "`n"

    Write-Utf8NoBom (Join-Path $workDir 'autoinstall.yaml') $autoinstallYaml
    Write-Utf8NoBom (Join-Path $workDir 'meta-data') $mdRendered
    Write-Utf8NoBom (Join-Path $workDir 'build-info.json') (($sig | ConvertTo-Json -Depth 10))
    Copy-Item -Force $firstbootScript (Join-Path $workDir 'max-firstboot.sh')
    Copy-Item -Force $firstbootService (Join-Path $workDir 'max-firstboot.service')
    Copy-Item -Force $postinstallScript (Join-Path $workDir 'postinstall.sh')

    $runSh = Join-Path $workDir 'run.sh'
    $scriptLines = @(
        'set -euo pipefail',
        'mkdir -p /work/iso',
        'BASE=/in/base.iso',
        ('OUT=/out/{0}' -f [System.IO.Path]::GetFileName($OutIsoPath)),
        'rm -f "$OUT" || true',
        'xorriso -osirrox on -indev "$BASE" -extract / /work/iso >/dev/null',
        'chmod -R u+w /work/iso || true',
        'cp /work/autoinstall.yaml /work/iso/autoinstall.yaml',
        'mkdir -p /work/iso/max-installer',
        'cp /work/max-firstboot.sh /work/iso/max-installer/max-firstboot.sh',
        'cp /work/max-firstboot.service /work/iso/max-installer/max-firstboot.service',
        'cp /work/postinstall.sh /work/iso/max-installer/postinstall.sh',
        'cat > /work/iso/boot/grub/grub.cfg <<''EOF''',
        'search --set=root --file /casper/vmlinuz',
        'set default=0',
        'set timeout=0',
        'menuentry "Autoinstall Ubuntu Server" {',
        '  linux /casper/vmlinuz autoinstall ---',
        '  initrd /casper/initrd',
        '}',
        'EOF',
        'mkdir -p /work/iso/EFI/boot',
        'grub-mkstandalone --format=x86_64-efi --output=/work/iso/EFI/boot/bootx64.efi --locales="" --fonts="" "boot/grub/grub.cfg=/work/iso/boot/grub/grub.cfg"',
        'dd if=/dev/zero of=/work/iso/boot/grub/efi.img bs=1M count=10 >/dev/null 2>&1',
        'mkfs.vfat /work/iso/boot/grub/efi.img >/dev/null',
        'mmd -i /work/iso/boot/grub/efi.img efi efi/boot',
        'mcopy -i /work/iso/boot/grub/efi.img /work/iso/EFI/boot/bootx64.efi ::efi/boot/',
        'cd /work/iso',
        'chmod u+w md5sum.txt || true',
        'rm -f md5sum.txt',
        'find . -type f ! -name md5sum.txt ! -path "./ubuntu/*" -print0 | xargs -0 md5sum > md5sum.txt',
        'cd /work',
        'xorriso -as mkisofs -iso-level 3 -o "$OUT" -full-iso9660-filenames -volid "UBUNTU_MAX_AUTO" -eltorito-boot boot/grub/i386-pc/eltorito.img -no-emul-boot -boot-load-size 4 -boot-info-table -eltorito-alt-boot -e boot/grub/efi.img -no-emul-boot -isohybrid-gpt-basdat /work/iso'
    )
    Write-Utf8NoBom $runSh ($scriptLines -join "`n")

    $baseIsoAbs = (Resolve-Path $BaseIsoPath).Path
    $outDirAbs = (Resolve-Path $outDir).Path
    $workDirAbs = (Resolve-Path $workDir).Path
    if (Test-Path $OutIsoPath) {
        Release-IsoLocks $OutIsoPath
        Remove-Item -Force $OutIsoPath
    }

    $args = @(
        'run','--rm',
        '--entrypoint','/bin/bash',
        '-v',"$baseIsoAbs`:/in/base.iso:ro",
        '-v',"$outDirAbs`:/out",
        '-v',"$workDirAbs`:/work",
        $BuilderImage,
        '-lc','bash /work/run.sh'
    )
    & docker @args
    if ($LASTEXITCODE -ne 0 -or -not (Test-Path $OutIsoPath)) {
        throw 'Failed to build the automated Ubuntu installer ISO.'
    }

    try {
        Copy-Item -Force $OutIsoPath $cachedIso
        Write-Utf8NoBom $cachedMeta (@{ signature_sha256 = $sigHash } | ConvertTo-Json)
    } catch {}

    if (Test-Path $workDir) { Remove-DirFast $workDir }
}

function Remove-TempVm([string]$Name) {
    $vm = Get-VM -Name $Name -ErrorAction SilentlyContinue
    if ($null -eq $vm) { return }
    if ($vm.State -ne 'Off') {
        Stop-VM -Name $Name -TurnOff -Force -ErrorAction SilentlyContinue | Out-Null
    }
    try {
        Get-VMDvdDrive -VMName $Name -ErrorAction SilentlyContinue | ForEach-Object {
            Set-VMDvdDrive -VMName $Name -ControllerNumber $_.ControllerNumber -ControllerLocation $_.ControllerLocation -Path $null -ErrorAction SilentlyContinue | Out-Null
        }
    } catch {}
    Remove-VM -Name $Name -Force -ErrorAction SilentlyContinue
}

function Ensure-BuildVm([string]$VmName, [string]$SwitchName, [string]$MgmtSwitchName, [string]$VhdxPath, [string]$IsoPath, [int]$MemoryStartupGB, [int]$OsDiskGB, [string]$LanMac, [string]$MgmtMac, [switch]$Force) {
    if ($Force) {
        Remove-TempVm $VmName
        if (Test-Path $VhdxPath) { Remove-Item -Force $VhdxPath }
    }

    $vm = Get-VM -Name $VmName -ErrorAction SilentlyContinue
    if ($null -ne $vm -and $vm.State -ne 'Off') {
        Stop-VM -Name $VmName -TurnOff -Force -ErrorAction SilentlyContinue | Out-Null
        $vm = Get-VM -Name $VmName -ErrorAction SilentlyContinue
    }

    $diskBytes = $OsDiskGB * 1GB
    $memoryBytes = $MemoryStartupGB * 1GB
    if (-not (Test-Path $VhdxPath)) {
        New-VHD -Path $VhdxPath -Dynamic -SizeBytes $diskBytes | Out-Null
    }

    if ($null -eq $vm) {
        New-VM -Name $VmName -Generation 2 -MemoryStartupBytes $memoryBytes -SwitchName $SwitchName -NoVHD | Out-Null
        Add-VMHardDiskDrive -VMName $VmName -ControllerType SCSI -ControllerNumber 0 -ControllerLocation 0 -Path $VhdxPath | Out-Null
        Add-VMDvdDrive -VMName $VmName -ControllerNumber 0 -ControllerLocation 1 -Path $IsoPath | Out-Null
        Add-VMNetworkAdapter -VMName $VmName -SwitchName $MgmtSwitchName -Name 'mgmt' | Out-Null
    } else {
        $dvd = Get-VMDvdDrive -VMName $VmName -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($null -eq $dvd) {
            Add-VMDvdDrive -VMName $VmName -ControllerNumber 0 -ControllerLocation 1 -Path $IsoPath | Out-Null
        } else {
            Set-VMDvdDrive -VMName $VmName -ControllerNumber $dvd.ControllerNumber -ControllerLocation $dvd.ControllerLocation -Path $IsoPath | Out-Null
        }
        $disk = Get-VMHardDiskDrive -VMName $VmName -ErrorAction SilentlyContinue | Where-Object { $_.Path -eq $VhdxPath } | Select-Object -First 1
        if ($null -eq $disk) {
            Add-VMHardDiskDrive -VMName $VmName -ControllerType SCSI -ControllerNumber 0 -ControllerLocation 0 -Path $VhdxPath | Out-Null
        }
        $mgmtAdapter = Get-VMNetworkAdapter -VMName $VmName -Name 'mgmt' -ErrorAction SilentlyContinue
        if (-not $mgmtAdapter) {
            Add-VMNetworkAdapter -VMName $VmName -SwitchName $MgmtSwitchName -Name 'mgmt' | Out-Null
        }
    }

    Get-VMNetworkAdapter -VMName $VmName | Where-Object { $_.Name -ne 'mgmt' } | Set-VMNetworkAdapter -StaticMacAddress $LanMac | Out-Null
    try { Set-VMNetworkAdapter -VMName $VmName -Name 'mgmt' -StaticMacAddress $MgmtMac | Out-Null } catch {}
    Set-VMProcessor -VMName $VmName -Count 2 | Out-Null
    Set-VMMemory -VMName $VmName -DynamicMemoryEnabled $false -StartupBytes $memoryBytes | Out-Null
    Set-VM -Name $VmName -AutomaticStopAction ShutDown -AutomaticCheckpointsEnabled $false -CheckpointType Disabled | Out-Null
    Set-VMFirmware -VMName $VmName -EnableSecureBoot Off | Out-Null
    $dvdDrive = Get-VMDvdDrive -VMName $VmName | Select-Object -First 1
    Set-VMFirmware -VMName $VmName -FirstBootDevice $dvdDrive | Out-Null
}

function Wait-ForVmPowerOff([string]$VmName, [int]$TimeoutMinutes) {
    $deadline = (Get-Date).AddMinutes($TimeoutMinutes)
    while ((Get-Date) -lt $deadline) {
        $vm = Get-VM -Name $VmName -ErrorAction Stop
        if ($vm.State -eq 'Off') {
            return
        }
        Start-Sleep -Seconds 15
    }
    throw "Timed out waiting for Ubuntu install VM '$VmName' to power off."
}

try {
    if (-not (Ensure-ElevatedIfNeeded)) {
        Show-Completion
        exit 0
    }

    $projectRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
    $secretsPath = Join-Path $projectRoot 'secrets'
    $downloadsPath = Join-Path $projectRoot $DownloadsDir
    $artifactsPath = Join-Path $projectRoot $ArtifactsDir
    $stateDir = Join-Path $projectRoot 'state\image-build'
    $sourceIsoName = [System.IO.Path]::GetFileName($SourceIsoUrl)
    $sourceIsoPath = Join-Path $downloadsPath $sourceIsoName
    $patchedIsoPath = Join-Path $stateDir 'ubuntu-max-autoinstall.iso'
    $vmDiskPath = Join-Path $stateDir 'max-ubuntu-base-build.vhdx'
    $outputPath = Join-Path $artifactsPath $OutputName
    $manifestPath = Join-Path $artifactsPath (($OutputName -replace '\.vhdx$', '') + '.json')

    New-Item -ItemType Directory -Force -Path $downloadsPath, $artifactsPath, $stateDir, $secretsPath | Out-Null

    Write-Step 'Checking Docker'
    Ensure-Docker

    Write-Step 'Preparing build SSH key'
    $buildKeys = Ensure-RepoSshKeypair -BasePath $secretsPath -VmName $TempVmName
    $buildPublicKey = Get-Content $buildKeys.PublicKeyPath -Raw
    $buildLanMac = Get-DeterministicMac ("{0}|lan|{1}" -f $TempVmName, $SwitchName)
    $buildMgmtMac = Get-DeterministicMac ("{0}|mgmt|{1}" -f $TempVmName, $MgmtSwitchName)

    Write-Step 'Downloading Ubuntu live-server ISO'
    Ensure-FileDownload $SourceIsoUrl $sourceIsoPath -Refresh:$RefreshSource

    Write-Step 'Building ISO remaster container'
    Ensure-IsoBuilderImage $projectRoot $BuilderTag -Rebuild:$RebuildBuilder

    if (Test-Admin) { Release-IsoLocks $patchedIsoPath }

    Write-Step 'Building automated Ubuntu installer ISO'
    $buildLanMacColon = ($buildLanMac -replace '(.{2})(?!$)','$1:').ToLowerInvariant()
    $buildMgmtMacColon = ($buildMgmtMac -replace '(.{2})(?!$)','$1:').ToLowerInvariant()
    $vars = @{
        '__HOSTNAME__' = 'max-box'
        '__INSTANCE_ID__' = ('max-build-{0}' -f (Get-Date -Format 'yyyyMMddHHmmss'))
        '__SSH_PUBLIC_KEY__' = $buildPublicKey.Trim()
        '__MAC_LAN__' = $buildLanMacColon
        '__MAC_MGMT__' = $buildMgmtMacColon
        '__MGMT_IP__' = $MgmtVmIp
        '__MGMT_PREFIX__' = $MgmtPrefixLength.ToString()
    }
    Build-UbuntuAutoinstallIso -RepoRoot $projectRoot -BaseIsoPath $sourceIsoPath -OutIsoPath $patchedIsoPath -BuilderImage $BuilderTag -Vars $vars

    if ($IsoOnly) {
        Write-Step 'Patched installer ISO ready'
        Write-Host "Patched ISO: $patchedIsoPath"
        exit 0
    }

    Require-Admin

    Write-Step 'Checking Hyper-V'
    if (-not (Get-Command Get-VM -ErrorAction SilentlyContinue)) {
        throw 'Hyper-V PowerShell cmdlets are not available.'
    }

    Write-Step 'Preparing network switches for build VM'
    $SwitchName = Ensure-ExternalSwitch $SwitchName $NetAdapterName
    Ensure-InternalSwitch $MgmtSwitchName $MgmtHostIp $MgmtPrefixLength

    Write-Step 'Preparing temporary Hyper-V build VM'
    Ensure-BuildVm -VmName $TempVmName -SwitchName $SwitchName -MgmtSwitchName $MgmtSwitchName -VhdxPath $vmDiskPath -IsoPath $patchedIsoPath -MemoryStartupGB $MemoryStartupGB -OsDiskGB $OsDiskGB -LanMac $buildLanMac -MgmtMac $buildMgmtMac -Force:$ForceRecreate

    Write-Step 'Running unattended Ubuntu installation'
    Start-VM -Name $TempVmName | Out-Null
    Wait-ForVmPowerOff -VmName $TempVmName -TimeoutMinutes $InstallTimeoutMinutes

    Write-Step 'Validating build result'
    $vmDiskInfo = Get-Item $vmDiskPath -ErrorAction SilentlyContinue
    $minSizeBytes = 500MB
    if (-not $vmDiskInfo -or $vmDiskInfo.Length -lt $minSizeBytes) {
        $actualMb = if ($vmDiskInfo) { [math]::Round($vmDiskInfo.Length / 1MB, 1) } else { 0 }
        Write-Host ''
        Write-Host ("Build VHDX is only {0} MB - Ubuntu installation likely failed." -f $actualMb) -ForegroundColor Red
        Write-Host "The build VM '$TempVmName' is preserved for inspection."
        Write-Host 'Check the VM console in Hyper-V Manager for errors.'
        throw "Base image build failed: VHDX too small ($actualMb MB). Check build VM console."
    }

    Write-Step 'Finalizing base image artifact'
    Copy-Item -Force $vmDiskPath $outputPath
    $manifest = [ordered]@{
        built_at_utc = (Get-Date).ToUniversalTime().ToString('o')
        source_iso_url = $SourceIsoUrl
        source_iso_file = $sourceIsoPath
        patched_iso = $patchedIsoPath
        output_vhdx = $outputPath
        builder_tag = $BuilderTag
        temp_vm_name = $TempVmName
        guest_os = 'ubuntu-24.04'
    }
    $manifest | ConvertTo-Json -Depth 5 | Set-Content $manifestPath

    Write-Step 'Cleaning up temporary build VM'
    Remove-TempVm $TempVmName

    Write-Step 'Base image ready'
    Write-Host "Base VHDX: $outputPath"
    Write-Host "Manifest:  $manifestPath"
    Write-Host ''
    Write-Host 'Next:'
    Write-Host '1. Run install-max.bat'
    Write-Host '2. The Hyper-V installer will use this VHDX as the base image'
    exit 0
}
catch {
    $script:HadError = $true
    Write-Host ''
    Write-Host $_
    exit 1
}
finally {
    Show-Completion
}
