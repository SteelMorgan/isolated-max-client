$ErrorActionPreference = 'Stop'

function Test-Admin {
    $current = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object Security.Principal.WindowsPrincipal($current)
    return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Write-Step([string]$Message) {
    Write-Host ''
    Write-Host "== $Message"
}

function Write-Utf8NoBom([string]$Path, [string]$Text) {
    $encoding = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllText($Path, $Text.Replace("`r`n", "`n"), $encoding)
}

function Get-StringSha256([string]$Text) {
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        $bytes = [System.Text.Encoding]::UTF8.GetBytes($Text)
        $hash = $sha.ComputeHash($bytes)
        return ([System.BitConverter]::ToString($hash).Replace('-', '').ToLowerInvariant())
    } finally {
        $sha.Dispose()
    }
}

function Get-FileSha256([string]$Path) {
    if (-not (Test-Path $Path)) { return $null }
    return (Get-FileHash -Algorithm SHA256 -Path $Path).Hash.ToLowerInvariant()
}

function Get-DeterministicMac([string]$Seed) {
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        $bytes = [System.Text.Encoding]::UTF8.GetBytes($Seed)
        $hash = $sha.ComputeHash($bytes)
        return ('00155D{0:X2}{1:X2}{2:X2}' -f $hash[0], $hash[1], $hash[2])
    } finally {
        $sha.Dispose()
    }
}

function Ensure-RepoSshKeypair([string]$BasePath, [string]$VmName) {
    $sshDir = Join-Path $BasePath ("ssh\{0}" -f $VmName)
    New-Item -ItemType Directory -Force -Path $sshDir | Out-Null

    $priv = [System.IO.Path]::GetFullPath((Join-Path $sshDir 'id_ed25519'))
    $pub = [System.IO.Path]::GetFullPath((Join-Path $sshDir 'id_ed25519.pub'))

    if (-not (Test-Path $priv) -or -not (Test-Path $pub)) {
        try { Remove-Item -Force $priv -ErrorAction SilentlyContinue } catch {}
        try { Remove-Item -Force $pub -ErrorAction SilentlyContinue } catch {}

        $argumentString = '-t ed25519 -f "{0}" -N "" -C "max-box:{1}" -q' -f $priv, $VmName
        $process = Start-Process -FilePath 'ssh-keygen.exe' -ArgumentList $argumentString -Wait -NoNewWindow -PassThru
        if ($process.ExitCode -ne 0) {
            throw "ssh-keygen failed with exit code $($process.ExitCode) for $priv"
        }
        if (-not (Test-Path $priv) -or -not (Test-Path $pub)) {
            throw "Failed to generate SSH keypair at $priv"
        }
    }

    [ordered]@{
        PrivateKeyPath = $priv
        PublicKeyPath = $pub
    }
}

function Get-XpraPath {
    $candidates = @(
        (Get-Command xpra.exe -ErrorAction SilentlyContinue | Select-Object -ExpandProperty Source -ErrorAction SilentlyContinue),
        (Get-Command xpra -ErrorAction SilentlyContinue | Select-Object -ExpandProperty Source -ErrorAction SilentlyContinue),
        (Get-Command xpra_cmd.exe -ErrorAction SilentlyContinue | Select-Object -ExpandProperty Source -ErrorAction SilentlyContinue)
    ) | Where-Object { $_ }
    if ($candidates.Count -gt 0) { return $candidates[0] }

    $roots = @(
        "$env:LOCALAPPDATA\Microsoft\WinGet\Packages",
        "$env:ProgramFiles",
        "$env:ProgramFiles(x86)"
    ) | Where-Object { $_ -and (Test-Path $_) }

    foreach ($root in $roots) {
        $found = Get-ChildItem $root -Recurse -Include xpra.exe,xpra_cmd.exe -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($found) { return $found.FullName }
    }

    return $null
}

function New-RandomSecret([int]$Length = 32) {
    $rng = [System.Security.Cryptography.RandomNumberGenerator]::Create()
    try {
        $bytes = New-Object byte[] $Length
        $rng.GetBytes($bytes)
        return [Convert]::ToBase64String($bytes).Substring(0, $Length)
    } finally {
        $rng.Dispose()
    }
}

function Get-SshOptions([string]$IdentityFile, [string]$KnownHostsFile = '') {
    $opts = @(
        '-o', 'BatchMode=yes',
        '-o', 'ConnectTimeout=10',
        '-o', 'ConnectionAttempts=1',
        '-o', 'StrictHostKeyChecking=accept-new',
        '-o', 'IdentitiesOnly=yes',
        '-i', $IdentityFile
    )
    if ($KnownHostsFile) {
        $opts += @('-o', "UserKnownHostsFile=$KnownHostsFile")
    } else {
        # Default: per-key known_hosts file next to the identity file
        $khFile = Join-Path (Split-Path $IdentityFile) 'known_hosts'
        $opts += @('-o', "UserKnownHostsFile=$khFile")
    }
    return $opts
}

function Invoke-Ssh([string]$RemoteHost, [string]$User, [string]$IdentityFile, [string]$Command) {
    $opts = Get-SshOptions $IdentityFile
    $opts += ("{0}@{1}" -f $User, $RemoteHost)
    $opts += $Command
    $prevEAP = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    & ssh @opts 2>&1
    $ErrorActionPreference = $prevEAP
    if ($LASTEXITCODE -ne 0) {
        throw "SSH command failed: $Command"
    }
}

function Copy-ToGuest([string]$SourcePath, [string]$RemoteHost, [string]$User, [string]$IdentityFile, [string]$RemotePath) {
    $opts = Get-SshOptions $IdentityFile
    $opts += @('-r', $SourcePath, ("{0}@{1}:{2}" -f $User, $RemoteHost, $RemotePath))
    $prevEAP = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    & scp @opts 2>&1
    $ErrorActionPreference = $prevEAP
    if ($LASTEXITCODE -ne 0) {
        throw "SCP failed for $SourcePath"
    }
}

function Copy-ToGuestAndNormalize([string]$SourcePath, [string]$RemoteHost, [string]$User, [string]$IdentityFile, [string]$RemotePath) {
    Copy-ToGuest $SourcePath $RemoteHost $User $IdentityFile $RemotePath
    $remoteName = Split-Path -Leaf $SourcePath
    $normalizeCmd = "find ${RemotePath}/${remoteName} -type f \( -name '*.sh' -o -name '*.env' -o -name '*.service' -o -name '*.conf' -o -name '*.example' \) -exec sed -i 's/\r$//' {} + && find ${RemotePath}/${remoteName} -type f -name '*.sh' -exec chmod +x {} +"
    Invoke-Ssh $RemoteHost $User $IdentityFile $normalizeCmd
}

function Remove-DirFast([string]$Path) {
    if (-not $Path -or -not (Test-Path -LiteralPath $Path)) { return }
    Remove-Item -LiteralPath $Path -Recurse -Force -ErrorAction SilentlyContinue
}

function Render-Template([string]$Content, [hashtable]$Vars) {
    $result = $Content
    foreach ($key in $Vars.Keys) {
        $result = $result.Replace($key, [string]$Vars[$key])
    }
    return $result
}

function Get-HyperVFeatureState {
    try {
        $feature = Get-CimInstance Win32_OptionalFeature | Where-Object { $_.Name -eq 'Microsoft-Hyper-V-All' } | Select-Object -First 1
        if ($feature) { return [int]$feature.InstallState }
    } catch {}
    return $null
}

function Ensure-ExternalSwitch([string]$Name, [string]$AdapterName) {
    $na = Get-NetAdapter -Name $AdapterName -ErrorAction SilentlyContinue
    if ($null -eq $na) {
        $avail = Get-NetAdapter -Physical -ErrorAction SilentlyContinue | Select-Object -ExpandProperty Name
        $hint = ''
        if ($avail) { $hint = 'Available physical adapters: ' + ($avail -join ', ') }
        throw "Physical network adapter '$AdapterName' not found. $hint"
    }
    if ($na.Status -ne 'Up') {
        throw "Physical adapter '$AdapterName' status is '$($na.Status)'. External switch requires adapter Up."
    }
    $wantDesc = $na.InterfaceDescription

    # Check if switch with requested name already exists
    $existing = Get-VMSwitch -Name $Name -ErrorAction SilentlyContinue
    if ($null -ne $existing) {
        if ($existing.SwitchType -ne 'External') {
            throw "VMSwitch '$Name' already exists but is not External (type=$($existing.SwitchType)). Delete/rename it or set a different SwitchName."
        }
        $haveDesc = $existing.NetAdapterInterfaceDescription
        if ($haveDesc -and $wantDesc -and ($haveDesc -ne $wantDesc)) {
            throw "VMSwitch '$Name' is bound to a different adapter. Requested='$AdapterName' ('$wantDesc'), existing='$haveDesc'. Fix: delete the switch or change SwitchName."
        }
        Write-Host "External switch '$Name' already exists and is bound to '$AdapterName'."
        return $Name
    }

    # Check if this adapter is already bound to another external switch
    $allExternal = @(Get-VMSwitch -SwitchType External -ErrorAction SilentlyContinue)
    foreach ($sw in $allExternal) {
        if ($sw.NetAdapterInterfaceDescription -eq $wantDesc) {
            Write-Host "Adapter '$AdapterName' is already bound to external switch '$($sw.Name)'. Reusing it instead of creating '$Name'."
            return $sw.Name
        }
    }

    # No existing switch uses this adapter — create a new one
    Write-Host "Creating external switch '$Name' bound to '$AdapterName'..."
    New-VMSwitch -Name $Name -NetAdapterName $AdapterName -AllowManagementOS $true | Out-Null
    return $Name
}

function Ensure-InternalSwitch([string]$Name, [string]$HostIp, [int]$PrefixLength) {
    $existing = Get-VMSwitch -Name $Name -ErrorAction SilentlyContinue
    if ($null -eq $existing) {
        New-VMSwitch -Name $Name -SwitchType Internal | Out-Null
    } elseif ($existing.SwitchType -ne 'Internal') {
        throw "VMSwitch '$Name' already exists but is not Internal."
    }

    $vEth = "vEthernet ($Name)"
    $have = @(Get-NetIPAddress -InterfaceAlias $vEth -AddressFamily IPv4 -ErrorAction SilentlyContinue |
              ForEach-Object { $_.IPAddress.Trim() })
    if ($have -notcontains $HostIp) {
        try {
            New-NetIPAddress -InterfaceAlias $vEth -IPAddress $HostIp -PrefixLength $PrefixLength -ErrorAction Stop | Out-Null
        } catch {
            $msg = $_.Exception.Message
            $isAlreadyExists = ($msg -match 'already exists') -or ($msg -match 'HRESULT') -or ($msg -match '0x80041001')
            if (-not $isAlreadyExists) {
                throw
            }
        }
    }

    # Ensure Windows Firewall treats the mgmt switch as Private —
    # Public profile blocks SSH/ping to the VM.
    $profile = Get-NetConnectionProfile -InterfaceAlias $vEth -ErrorAction SilentlyContinue
    if ($profile -and $profile.NetworkCategory -ne 'Private') {
        Set-NetConnectionProfile -InterfaceAlias $vEth -NetworkCategory Private
        Write-Host "Set '$vEth' network profile to Private."
    }
}
