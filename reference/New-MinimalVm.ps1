#
# New-MinimalVm.ps1 — Create a minimal Ubuntu 24.04 Hyper-V VM with SSH access.
#
# Based on onec-infra/New-OnecInfraVm.ps1, stripped of all 1C/Docker/application-specific logic.
# Creates a lightweight VM suitable for running a desktop OS + messenger, nothing more.
#
# Prerequisites:
#   - Windows with Hyper-V enabled
#   - PowerShell run as Administrator
#   - Docker Desktop running (needed to build the autoinstall ISO via xorriso)
#   - SSH client (OpenSSH) installed
#
# Usage:
#   .\New-MinimalVm.ps1 -NetAdapterName "Ethernet"
#   .\New-MinimalVm.ps1 -VmName "my-vm" -NetAdapterName "Wi-Fi" -MemoryGB 1 -CpuCount 1
#

param(
  [string]$VmName = "self-max-client",
  [string]$SwitchName = "selfmax-external",
  [Parameter(Mandatory=$true)]
  [string]$NetAdapterName,

  # Internal management network (host<->VM), independent of LAN/DHCP.
  [string]$MgmtSwitchName = "selfmax-mgmt",
  [string]$MgmtHostIp = "192.168.251.1",
  [string]$MgmtVmIp = "192.168.251.2",
  [int]$MgmtPrefixLength = 24,

  [string]$SshPublicKeyPath = "",

  [int]$CpuCount = 1,
  [int]$MemoryGB = 2,

  [switch]$ForceRecreate,

  [string]$UbuntuIsoUrl = "https://releases.ubuntu.com/24.04/ubuntu-24.04.3-live-server-amd64.iso",
  [string]$UbuntuIsoPath = "",
  [int]$OsDiskGB = 20
)

$ErrorActionPreference = "Stop"

# ─── Helper functions ───────────────────────────────────────────────────────────

function Require-Admin {
  $isAdmin = ([Security.Principal.WindowsPrincipal] [Security.Principal.WindowsIdentity]::GetCurrent()
    ).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
  if (-not $isAdmin) {
    throw "Run PowerShell as Administrator."
  }
}

function Ensure-HyperV {
  if (-not (Get-Command -Name Get-VM -ErrorAction SilentlyContinue)) {
    throw "Hyper-V PowerShell module not available. Enable Hyper-V feature and reboot."
  }
}

function Remove-DirFast([string]$path) {
  if (-not $path) { return }
  try {
    if (-not (Test-Path -LiteralPath $path)) { return }
    $resolved = (Resolve-Path -LiteralPath $path -ErrorAction Stop).Path
    if ($resolved -match '^[A-Za-z]:\\?$') { throw "Refusing to delete drive root: $resolved" }
    & cmd /c "rmdir /s /q ""$resolved""" | Out-Null
  } catch {
    try { Remove-Item -LiteralPath $path -Recurse -Force -ErrorAction SilentlyContinue } catch {}
  }
}

function Ensure-ExternalSwitch([string]$name, [string]$adapter) {
  $existing = Get-VMSwitch -Name $name -ErrorAction SilentlyContinue
  if ($null -ne $existing) {
    if ($existing.SwitchType -ne "External") {
      throw "VMSwitch '$name' already exists but is not External (type=$($existing.SwitchType)). Delete/rename it or set a different SwitchName."
    }
    $na = Get-NetAdapter -Name $adapter -ErrorAction SilentlyContinue
    if ($null -eq $na) {
      $avail = Get-NetAdapter -Physical -ErrorAction SilentlyContinue | Select-Object -ExpandProperty Name
      $hint = ""
      if ($avail) { $hint = "Available physical adapters: " + ($avail -join ", ") }
      throw "Physical network adapter '$adapter' not found. $hint"
    }
    $wantDesc = $na.InterfaceDescription
    $haveDesc = $existing.NetAdapterInterfaceDescription
    if ($haveDesc -and $wantDesc -and ($haveDesc -ne $wantDesc)) {
      throw "VMSwitch '$name' is bound to a different adapter. Requested='$adapter' ('$wantDesc'), existing='$haveDesc'. Fix: delete the switch or change SwitchName."
    }
    if ($na.Status -ne "Up") {
      throw "Physical adapter '$adapter' status is '$($na.Status)'. External switch requires adapter Up."
    }
    return
  }

  $na = Get-NetAdapter -Name $adapter -ErrorAction SilentlyContinue
  if ($null -eq $na) {
    $avail = Get-NetAdapter -Physical -ErrorAction SilentlyContinue | Select-Object -ExpandProperty Name
    $hint = ""
    if ($avail) { $hint = "Available physical adapters: " + ($avail -join ", ") }
    throw "Physical network adapter '$adapter' not found. $hint"
  }
  if ($na.Status -ne "Up") {
    throw "Physical adapter '$adapter' status is '$($na.Status)'. External switch requires adapter Up."
  }
  New-VMSwitch -Name $name -NetAdapterName $adapter -AllowManagementOS $true | Out-Null
}

function Ensure-InternalSwitch([string]$name, [string]$hostIp, [int]$prefixLength) {
  $existing = Get-VMSwitch -Name $name -ErrorAction SilentlyContinue
  if ($null -eq $existing) {
    New-VMSwitch -Name $name -SwitchType Internal | Out-Null
  } elseif ($existing.SwitchType -ne "Internal") {
    throw "VMSwitch '$name' already exists but is not Internal (type=$($existing.SwitchType)). Delete/rename it."
  }
  $vEth = "vEthernet ($name)"
  $have = @(Get-NetIPAddress -InterfaceAlias $vEth -AddressFamily IPv4 -ErrorAction SilentlyContinue | Select-Object -ExpandProperty IPAddress)
  if ($have -notcontains $hostIp) {
    foreach ($ip in @(Get-NetIPAddress -InterfaceAlias $vEth -AddressFamily IPv4 -ErrorAction SilentlyContinue)) {
      try { Remove-NetIPAddress -InterfaceAlias $vEth -IPAddress $ip.IPAddress -Confirm:$false -ErrorAction SilentlyContinue | Out-Null } catch {}
    }
    New-NetIPAddress -InterfaceAlias $vEth -IPAddress $hostIp -PrefixLength $prefixLength -ErrorAction Stop | Out-Null
  }
}

function Compute-MacPair([string]$vmName, [string]$lanSwitchName, [string]$mgmtSwitchName) {
  $sha = [System.Security.Cryptography.SHA256]::Create()
  try {
    $seedLan = [System.Text.Encoding]::UTF8.GetBytes(("{0}|lan|{1}" -f $vmName, $lanSwitchName))
    $hashLan = $sha.ComputeHash($seedLan)
    $macDashLan = ("00-15-5D-{0:X2}-{1:X2}-{2:X2}" -f $hashLan[0], $hashLan[1], $hashLan[2])
    $macColonLan = $macDashLan.ToLowerInvariant().Replace("-", ":")

    $seedMgmt = [System.Text.Encoding]::UTF8.GetBytes(("{0}|mgmt|{1}" -f $vmName, $mgmtSwitchName))
    $hashMgmt = $sha.ComputeHash($seedMgmt)
    $macDashMgmt = ("00-15-5D-{0:X2}-{1:X2}-{2:X2}" -f $hashMgmt[0], $hashMgmt[1], $hashMgmt[2])
    $macColonMgmt = $macDashMgmt.ToLowerInvariant().Replace("-", ":")

    return [ordered]@{
      macDashLan = $macDashLan
      macColonLan = $macColonLan
      macDashMgmt = $macDashMgmt
      macColonMgmt = $macColonMgmt
    }
  } finally {
    $sha.Dispose()
  }
}

function Get-ScriptRoot {
  $here = $script:PSScriptRoot
  if (-not $here) { $here = $PSScriptRoot }
  if (-not $here) { throw "Cannot determine script directory (PSScriptRoot is empty)." }
  return (Resolve-Path $here).Path
}

function Resolve-SshKey([string]$path) {
  if ($path -and (Test-Path $path)) { return (Resolve-Path $path).Path }
  $candidates = @(
    (Join-Path $env:USERPROFILE ".ssh\\id_ed25519.pub"),
    (Join-Path $env:USERPROFILE ".ssh\\id_rsa.pub")
  )
  foreach ($p in $candidates) { if (Test-Path $p) { return (Resolve-Path $p).Path } }
  return $null
}

function Ensure-SshKeypair([string]$scriptRoot, [string]$vmName) {
  $sshDir = Join-Path $scriptRoot (".cache\\_ssh\\{0}" -f $vmName)
  New-Item -ItemType Directory -Force -Path $sshDir | Out-Null
  $priv = Join-Path $sshDir "id_ed25519"
  $pub = Join-Path $sshDir "id_ed25519.pub"

  if (-not (Test-Path $priv) -or -not (Test-Path $pub)) {
    if (-not (Get-Command ssh-keygen -ErrorAction SilentlyContinue)) {
      throw "ssh-keygen not found. Install Windows OpenSSH Client, or provide -SshPublicKeyPath."
    }
    try { Remove-Item -Force $priv -ErrorAction SilentlyContinue } catch {}
    try { Remove-Item -Force $pub -ErrorAction SilentlyContinue } catch {}
    & ssh-keygen -t ed25519 -f $priv -N "" -C ("{0}:{1}" -f "minimal-vm", $vmName) -q 2>&1 | Out-Null
    if (-not (Test-Path $priv) -or -not (Test-Path $pub)) {
      throw "Failed to generate SSH keypair at $priv"
    }
  }
  return [ordered]@{
    PrivateKeyPath = $priv
    PublicKeyPath = $pub
  }
}

function Write-TextFileUtf8NoBom([string]$path, [string]$text) {
  $t = $text.Replace("`r`n", "`n")
  [System.IO.File]::WriteAllText($path, $t, (New-Object System.Text.UTF8Encoding($false)))
}

function Sha256-String([string]$text) {
  $bytes = [System.Text.Encoding]::UTF8.GetBytes($text)
  $sha = [System.Security.Cryptography.SHA256]::Create()
  try { $hash = $sha.ComputeHash($bytes) } finally { $sha.Dispose() }
  return ([System.BitConverter]::ToString($hash)).Replace("-", "").ToLowerInvariant()
}

function Render-Template([string]$text, [hashtable]$vars) {
  foreach ($k in $vars.Keys) {
    $text = $text.Replace($k, $vars[$k])
  }
  return $text
}

function Require-DockerCli {
  if (-not (Get-Command docker -ErrorAction SilentlyContinue)) {
    throw "Docker CLI not found. Install Docker Desktop (required for autoinstall ISO builder)."
  }
  try { & docker version | Out-Null } catch {
    throw "Docker is not running or not accessible. Start Docker Desktop, then rerun."
  }
}

function Ensure-IsoBuilderImage([string]$scriptRoot) {
  $tag = "minimal-autoinstall-iso-builder:24.04-v1"
  $inspectOut = & docker image inspect $tag 2>&1
  if ($LASTEXITCODE -eq 0) {
    $checkOut = & docker run --rm $tag "command -v mkfs.vfat >/dev/null 2>&1 && echo ok || echo missing" 2>&1
    if (($checkOut -join "`n") -match "\bok\b") { return $tag }
  }

  $dockerfile = Join-Path $scriptRoot "iso\\iso-builder.Dockerfile"
  if (-not (Test-Path $dockerfile)) { throw "Missing ISO builder Dockerfile: $dockerfile" }
  $buildOut = & docker build -f $dockerfile -t $tag $scriptRoot 2>&1
  if ($LASTEXITCODE -ne 0) {
    $lines = @()
    if ($buildOut) { $lines = @($buildOut -split "`r?`n") }
    $tail = if ($lines.Count -gt 60) { ($lines[($lines.Count-60)..($lines.Count-1)] -join "`n") } else { ($lines -join "`n") }
    throw ("Failed to build ISO builder image (exit={0}). Output:`n{1}" -f $LASTEXITCODE, $tail)
  }
  return $tag
}

function Get-IsoBuildSignature([string]$scriptRoot, [string]$baseIsoPath, [hashtable]$vars) {
  $builderVersion = 1
  $tmplDir = Join-Path $scriptRoot "cloud-init"
  $userDataTmpl = Join-Path $tmplDir "autoinstall-user-data.yaml"
  $metaDataTmpl = Join-Path $tmplDir "autoinstall-meta-data.yaml"

  $baseIsoAbs = (Resolve-Path $baseIsoPath).Path
  $baseIsoInfo = Get-Item $baseIsoAbs
  $ud = Get-Content $userDataTmpl -Raw
  $md = Get-Content $metaDataTmpl -Raw

  $sshKeyText = ""
  if ($vars.ContainsKey("__SSH_PUBLIC_KEY__") -and $vars["__SSH_PUBLIC_KEY__"]) {
    $sshKeyText = [string]$vars["__SSH_PUBLIC_KEY__"]
  }

  $sigObj = [ordered]@{
    builder = [ordered]@{ version = $builderVersion }
    base_iso = [ordered]@{
      path = $baseIsoAbs
      length = [int64]$baseIsoInfo.Length
      last_write_utc = $baseIsoInfo.LastWriteTimeUtc.ToString("o")
    }
    templates = [ordered]@{
      autoinstall_user_data_sha256 = (Sha256-String $ud)
      autoinstall_meta_data_sha256 = (Sha256-String $md)
    }
    vars = [ordered]@{
      hostname = $vars["__HOSTNAME__"]
      instance_id = $vars["__INSTANCE_ID__"]
      mac_lan = $vars["__MAC_LAN__"]
      mac_mgmt = $vars["__MAC_MGMT__"]
      ssh_public_key_sha256 = (Sha256-String $sshKeyText)
    }
  }

  $sigJson = ($sigObj | ConvertTo-Json -Depth 10 -Compress)
  return [ordered]@{
    signature = $sigObj
    signature_json = $sigJson
    signature_sha256 = (Sha256-String $sigJson)
  }
}

function Build-AutoinstallIso([string]$scriptRoot, [string]$baseIsoPath, [string]$outIsoPath, [hashtable]$vars) {
  Require-DockerCli
  $image = Ensure-IsoBuilderImage $scriptRoot

  $tmplDir = Join-Path $scriptRoot "cloud-init"
  $userDataTmpl = Join-Path $tmplDir "autoinstall-user-data.yaml"
  $metaDataTmpl = Join-Path $tmplDir "autoinstall-meta-data.yaml"
  if (-not (Test-Path $userDataTmpl)) { throw "Missing autoinstall template: $userDataTmpl" }
  if (-not (Test-Path $metaDataTmpl)) { throw "Missing autoinstall template: $metaDataTmpl" }

  $sig = Get-IsoBuildSignature $scriptRoot $baseIsoPath $vars
  $sigHash = $sig.signature_sha256
  $cacheRoot = Join-Path (Split-Path -Parent (Resolve-Path $baseIsoPath).Path) "_iso-cache"
  if (-not (Test-Path $cacheRoot)) { New-Item -ItemType Directory -Force -Path $cacheRoot | Out-Null }
  $cachedIso = Join-Path $cacheRoot ("ubuntu-autoinstall-{0}.iso" -f $sigHash)
  $cachedMeta = Join-Path $cacheRoot ("ubuntu-autoinstall-{0}.json" -f $sigHash)

  Write-Host ("[ISO] base={0}" -f (Resolve-Path $baseIsoPath).Path)
  Write-Host ("[ISO] signature_sha256={0}" -f $sigHash)

  # Check cache
  if ((Test-Path $cachedIso) -and (Test-Path $cachedMeta)) {
    try {
      $meta = Get-Content $cachedMeta -Raw | ConvertFrom-Json
      if ($meta.signature_sha256 -eq $sigHash) {
        Write-Host "[ISO] cache_hit=yes"
        Copy-Item -Force $cachedIso $outIsoPath
        return
      }
    } catch {}
  }
  Write-Host "[ISO] cache_hit=no (building ISO via Docker/xorriso)"

  $outDir = [System.IO.Path]::GetDirectoryName($outIsoPath)
  try { Remove-Item -Force $outIsoPath -ErrorAction SilentlyContinue } catch {}

  $workDir = Join-Path $outDir "iso-work"
  if (Test-Path $workDir) { Remove-DirFast $workDir }
  New-Item -ItemType Directory -Force -Path $workDir | Out-Null

  # Render autoinstall yaml (strip #cloud-config header — ISO root needs raw autoinstall: block)
  $udRaw = Get-Content $userDataTmpl -Raw
  $udRendered = Render-Template $udRaw $vars
  $udLines = $udRendered -split "`r?`n"
  $start = 0
  for ($i = 0; $i -lt $udLines.Length; $i++) {
    if ($udLines[$i] -match "^\s*autoinstall\s*:") { $start = $i; break }
  }
  $autoinstallYaml = ($udLines[$start..($udLines.Length-1)] -join "`n") + "`n"

  $buildInfo = [ordered]@{
    signature_sha256 = $sigHash
    generated_at_utc = (Get-Date).ToUniversalTime().ToString("o")
    signature = $sig.signature
  } | ConvertTo-Json -Depth 10
  Write-TextFileUtf8NoBom (Join-Path $workDir "build-info.json") $buildInfo

  $baseIsoAbs = (Resolve-Path $baseIsoPath).Path
  $outDirAbs = (Resolve-Path $outDir).Path
  $workDirAbs = (Resolve-Path $workDir).Path
  $outName = [System.IO.Path]::GetFileName($outIsoPath)

  $runSh = Join-Path $workDir "run.sh"
  $scriptLines = @(
    "set -euo pipefail",
    "mkdir -p /work/iso",
    "",
    "BASE=/in/base.iso",
    ("OUT=/out/{0}" -f $outName),
    'rm -f "$OUT" || true',
    "",
    '# Extract ISO',
    'xorriso -osirrox on -indev "$BASE" -extract / /work/iso >/dev/null',
    'chmod -R u+w /work/iso || true',
    "",
    '# Place autoinstall.yaml at ISO root',
    'cp /work/autoinstall.yaml /work/iso/autoinstall.yaml',
    "",
    '# Write minimal grub.cfg for UEFI boot',
    'cat > /work/iso/boot/grub/grub.cfg <<''EOF''',
    'search --set=root --file /casper/vmlinuz',
    'set default=0',
    'set timeout=0',
    'menuentry "Autoinstall Ubuntu Server" {',
    '  linux /casper/vmlinuz autoinstall ---',
    '  initrd /casper/initrd',
    '}',
    'EOF',
    "",
    '# Build UEFI boot image',
    'mkdir -p /work/iso/EFI/boot',
    'grub-mkstandalone --format=x86_64-efi --output=/work/iso/EFI/boot/bootx64.efi --locales="" --fonts="" "boot/grub/grub.cfg=/work/iso/boot/grub/grub.cfg"',
    'dd if=/dev/zero of=/work/iso/boot/grub/efi.img bs=1M count=10 >/dev/null 2>&1',
    'mkfs.vfat /work/iso/boot/grub/efi.img >/dev/null',
    'mmd -i /work/iso/boot/grub/efi.img efi efi/boot',
    'mcopy -i /work/iso/boot/grub/efi.img /work/iso/EFI/boot/bootx64.efi ::efi/boot/',
    "",
    '# Update MD5 sums',
    'cd /work/iso',
    'chmod u+w md5sum.txt || true',
    'rm -f md5sum.txt',
    'find . -type f ! -name md5sum.txt ! -path "./ubuntu/*" -print0 | xargs -0 md5sum > md5sum.txt',
    "",
    '# Repack ISO with BIOS+UEFI',
    'cd /work',
    'xorriso -as mkisofs -iso-level 3 -o "$OUT" -full-iso9660-filenames -volid "UBUNTU_2404_AUTOINSTALL" -eltorito-boot boot/grub/i386-pc/eltorito.img -no-emul-boot -boot-load-size 4 -boot-info-table -eltorito-alt-boot -e boot/grub/efi.img -no-emul-boot -isohybrid-gpt-basdat /work/iso'
  )
  Write-TextFileUtf8NoBom $runSh ($scriptLines -join "`n")

  # Provide rendered autoinstall.yaml into container
  $autoinstallPath = Join-Path $workDir "autoinstall.yaml"
  Write-TextFileUtf8NoBom $autoinstallPath $autoinstallYaml

  $args = @(
    "run","--rm",
    "--entrypoint","/bin/bash",
    "-v", "$baseIsoAbs`:/in/base.iso:ro",
    "-v", "$outDirAbs`:/out",
    "-v", "$workDirAbs`:/work",
    $image,
    "-lc","bash /work/run.sh"
  )
  & docker @args 2>&1 | ForEach-Object { Write-Host $_ }
  if ($LASTEXITCODE -ne 0) {
    throw "Failed to build autoinstall ISO (docker exit=$LASTEXITCODE)."
  }
  if (-not (Test-Path $outIsoPath)) { throw "ISO not found after build: $outIsoPath" }

  Write-Host ("[ISO] output_iso={0}" -f $outIsoPath)

  # Cache for future runs
  try {
    Copy-Item -Force $outIsoPath $cachedIso
    Write-TextFileUtf8NoBom $cachedMeta $buildInfo
    Write-Host ("[ISO] cached_iso={0}" -f $cachedIso)
  } catch {}

  # Clean up work directory
  if (Test-Path $workDir) {
    try {
      $workDirResolved = (Resolve-Path -LiteralPath $workDir -ErrorAction Stop).Path.TrimEnd('\')
      $outDirResolved = (Resolve-Path -LiteralPath $outDir -ErrorAction Stop).Path.TrimEnd('\')
      $expected = ($outDirResolved + "\iso-work")
      $marker = Join-Path $workDirResolved "build-info.json"
      if (($workDirResolved -ieq $expected) -and (Test-Path -LiteralPath $marker)) {
        Remove-DirFast $workDirResolved
      }
    } catch {}
  }
}

function Download-UbuntuIso([string]$url, [string]$cacheDir) {
  New-Item -ItemType Directory -Force -Path $cacheDir | Out-Null
  $isoPath = Join-Path $cacheDir "ubuntu-24.04-live-server-amd64.iso"
  if (-not (Test-Path $isoPath)) {
    Write-Host "[ISO] Downloading Ubuntu Server ISO..."
    Invoke-WebRequest -Uri $url -OutFile $isoPath
    Write-Host "[ISO] Download complete."
  }
  return $isoPath
}

function Test-IpInUse([string]$ip) {
  try {
    if (Test-Connection -ComputerName $ip -Count 1 -Quiet -ErrorAction SilentlyContinue) { return $true }
  } catch {}
  return $false
}

# ─── Main ────────────────────────────────────────────────────────────────────────

Require-Admin
Ensure-HyperV

$scriptRoot = Get-ScriptRoot
$kp = Ensure-SshKeypair $scriptRoot $VmName
$sshPriv = $kp.PrivateKeyPath
$sshKeyPath = $kp.PublicKeyPath

if ($SshPublicKeyPath -and (Test-Path $SshPublicKeyPath)) {
  $sshKeyPath = (Resolve-Path $SshPublicKeyPath).Path
  $sshPriv = $null
}

$sshKey = (Get-Content $sshKeyPath -Raw).Trim()

$cacheDir = Join-Path $scriptRoot ".cache"
$vmDir = Join-Path $cacheDir $VmName

$macs = Compute-MacPair $VmName $SwitchName $MgmtSwitchName

# ─── Handle existing VM ──────────────────────────────────────────────────────────

$existingVm = Get-VM -Name $VmName -ErrorAction SilentlyContinue
if ($null -ne $existingVm) {
  if ($ForceRecreate) {
    try { Stop-VM -Name $VmName -TurnOff -Force -ErrorAction SilentlyContinue | Out-Null } catch {}
    try { Remove-VM -Name $VmName -Force -ErrorAction SilentlyContinue | Out-Null } catch {}
    if (Test-Path $vmDir) {
      Write-Host "[STEP] Removing VM directory: $vmDir"
      Remove-DirFast $vmDir
    }
  } else {
    # Ensure mgmt switch exists even when reusing VM
    Ensure-InternalSwitch $MgmtSwitchName $MgmtHostIp $MgmtPrefixLength

    try {
      $hasMgmt = $false
      $adapters = @(Get-VMNetworkAdapter -VMName $VmName -ErrorAction SilentlyContinue)
      foreach ($a in $adapters) {
        if (($a.Name -eq "mgmt") -or ($a.SwitchName -eq $MgmtSwitchName)) { $hasMgmt = $true; break }
      }
      if (-not $hasMgmt) {
        Add-VMNetworkAdapter -VMName $VmName -SwitchName $MgmtSwitchName -Name "mgmt" | Out-Null
      }
      Set-VMNetworkAdapter -VMName $VmName -StaticMacAddress $macs.macDashLan | Out-Null
      Set-VMNetworkAdapter -VMName $VmName -Name "mgmt" -StaticMacAddress $macs.macDashMgmt | Out-Null
    } catch {}

    if ($existingVm.State -ne "Running") {
      Start-VM -Name $VmName | Out-Null
    }
    Write-Host "[OK] VM already exists: $VmName"
    Write-Host ("     SSH (mgmt): ssh sandbox@{0}" -f $MgmtVmIp)
    return
  }
}

# ─── Create new VM ───────────────────────────────────────────────────────────────

New-Item -ItemType Directory -Force -Path $vmDir | Out-Null
$vmVhdx = Join-Path $vmDir "$VmName.vhdx"

# Download ISO
$isoPath = if ($UbuntuIsoPath -and (Test-Path $UbuntuIsoPath)) {
  (Resolve-Path $UbuntuIsoPath).Path
} else {
  Download-UbuntuIso $UbuntuIsoUrl $cacheDir
}

# Create OS disk
if (Test-Path $vmVhdx) { Remove-Item -Force $vmVhdx -ErrorAction SilentlyContinue }
New-VHD -Path $vmVhdx -SizeBytes ([Int64]$OsDiskGB * 1GB) -Dynamic | Out-Null

# Build autoinstall ISO
$bootIso = Join-Path $vmDir "ubuntu-autoinstall.iso"
$vars = @{
  "__SSH_PUBLIC_KEY__" = $sshKey
  "__HOSTNAME__" = $VmName
  "__INSTANCE_ID__" = ("{0}-{1}-{2}" -f $VmName, $macs.macColonLan, $macs.macColonMgmt)
  "__MAC_LAN__" = $macs.macColonLan
  "__MAC_MGMT__" = $macs.macColonMgmt
  "__MGMT_IP__" = $MgmtVmIp
  "__MGMT_PREFIX__" = $MgmtPrefixLength.ToString()
}

Write-Host "[STEP] Building autoinstall ISO..."
Build-AutoinstallIso $scriptRoot $isoPath $bootIso $vars

# Create Hyper-V switches
Ensure-ExternalSwitch $SwitchName $NetAdapterName
Ensure-InternalSwitch $MgmtSwitchName $MgmtHostIp $MgmtPrefixLength

# Create VM
$mem = [Int64]$MemoryGB * 1GB
New-VM -Name $VmName -Generation 2 -MemoryStartupBytes $mem -VHDPath $vmVhdx -SwitchName $SwitchName | Out-Null
Set-VMProcessor -VMName $VmName -Count $CpuCount | Out-Null

# Set deterministic MACs matching cloud-init netplan
Set-VMNetworkAdapter -VMName $VmName -StaticMacAddress $macs.macDashLan | Out-Null

# Add management NIC
Add-VMNetworkAdapter -VMName $VmName -SwitchName $MgmtSwitchName -Name "mgmt" | Out-Null
Set-VMNetworkAdapter -VMName $VmName -Name "mgmt" -StaticMacAddress $macs.macDashMgmt | Out-Null

# Disable Secure Boot (custom bootx64.efi is unsigned)
Set-VMFirmware -VMName $VmName -EnableSecureBoot Off -ErrorAction Stop | Out-Null
$fwCheck = Get-VMFirmware -VMName $VmName -ErrorAction SilentlyContinue
if ($fwCheck -and ($fwCheck.SecureBoot -eq [Microsoft.HyperV.PowerShell.OnOffState]::On)) {
  throw "Secure Boot is still enabled. Disable it to boot custom bootx64.efi."
}

# Disable automatic checkpoints
Set-VM -VMName $VmName -AutomaticCheckpointsEnabled $false | Out-Null

# Attach DVD and set boot order
Add-VMDvdDrive -VMName $VmName -Path $bootIso | Out-Null
$dvd = Get-VMDvdDrive -VMName $VmName | Select-Object -First 1
if ($dvd) {
  Set-VMFirmware -VMName $VmName -FirstBootDevice $dvd | Out-Null
}

# Start VM
Start-VM -Name $VmName | Out-Null

Write-Host ""
Write-Host "=============================================="
Write-Host "[OK] VM started: $VmName"
Write-Host "     CPU: $CpuCount, RAM: ${MemoryGB}GB, Disk: ${OsDiskGB}GB"
Write-Host ("     SSH (mgmt): ssh sandbox@{0}" -f $MgmtVmIp)
if ($sshPriv) {
  Write-Host ("     SSH key: {0}" -f $sshPriv)
  Write-Host ("     Full command: ssh -i ""{0}"" sandbox@{1}" -f $sshPriv, $MgmtVmIp)
}
Write-Host ""
Write-Host "     Ubuntu autoinstall is running. Wait ~10-15 minutes for installation to complete."
Write-Host "     The VM will reboot automatically after installation."
Write-Host "=============================================="
