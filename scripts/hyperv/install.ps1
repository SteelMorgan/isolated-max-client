[CmdletBinding()]
param(
    [Parameter(Mandatory=$true)]
    [string]$NetAdapterName,
    [string]$SwitchName = 'onec-external',
    [string]$MgmtSwitchName = 'onec-mgmt',
    [switch]$PreflightOnly,
    [switch]$ForceRecreate,
    [switch]$HoldOnExit,
    [ValidateSet("learn", "enforce")]
    [string]$NetworkMode = "learn",
    [string]$VmName = "max-box"
)

. (Join-Path $PSScriptRoot 'common.ps1')

$script:RelaunchedElevated = $false

function New-ScriptArgumentList {
    $args = @()
    $args += @('-NetAdapterName', $NetAdapterName)
    $args += @('-SwitchName', $SwitchName)
    $args += @('-MgmtSwitchName', $MgmtSwitchName)
    if ($PreflightOnly) { $args += '-PreflightOnly' }
    if ($ForceRecreate) { $args += '-ForceRecreate' }
    if ($HoldOnExit) { $args += '-HoldOnExit' }
    if ($NetworkMode) { $args += @('-NetworkMode', $NetworkMode) }
    if ($VmName) { $args += @('-VmName', $VmName) }
    return $args
}

function Convert-ToQuotedArgumentString([string[]]$Items) {
    return ($Items | ForEach-Object {
        if ($_ -match '[\s"]') {
            '"{0}"' -f (($_ -replace '"', '""'))
        } else {
            $_
        }
    }) -join ' '
}

function Ensure-Elevated {
    if (Test-Admin) { return $true }

    $script:RelaunchedElevated = $true
    $scriptPath = $PSCommandPath
    $innerArgs = @('-NoProfile','-ExecutionPolicy','Bypass','-File',('"{0}"' -f $scriptPath))
    $innerArgs += New-ScriptArgumentList
    $commandText = '& powershell.exe {0}' -f (Convert-ToQuotedArgumentString $innerArgs)

    if ($HoldOnExit) {
        $commandText = "{0}; Write-Host ''; Write-Host 'Completed. You can close this window.'; Read-Host 'Press Enter to close this window' | Out-Null" -f $commandText
    }

    Start-Process powershell.exe -Verb RunAs -ArgumentList @('-NoExit','-Command', $commandText)
    return $false
}

function Invoke-Bootstrap([string[]]$ExtraArgs) {
    $bootstrap = Join-Path $PSScriptRoot 'bootstrap.ps1'
    $args = @('-NoProfile','-ExecutionPolicy','Bypass','-File',('"{0}"' -f $bootstrap),'-AutoInstallDependencies','-NetAdapterName',$NetAdapterName,'-SwitchName',$SwitchName,'-MgmtSwitchName',$MgmtSwitchName,'-VmName',$VmName)
    if ($NetworkMode) { $args += @('-NetworkMode', $NetworkMode) }
    $args += $ExtraArgs

    $process = Start-Process -FilePath powershell.exe -ArgumentList $args -Wait -NoNewWindow -PassThru
    return [int]$process.ExitCode
}

function Wait-BeforeClose([int]$ExitCode) {
    if (-not $HoldOnExit) { return }
    if ($script:RelaunchedElevated) {
        Write-Host ''
        Write-Host 'An elevated installer window was opened. Continue in that window.'
        return
    }

    Write-Host ''
    if ($ExitCode -eq 0) {
        Write-Host 'Completed. You can close this window.'
    } else {
        Write-Host 'Completed with errors. Review the messages above before closing this window.'
    }

    try {
        Read-Host 'Press Enter to close this window' | Out-Null
    } catch {}
}

function Invoke-Main {
    $elevated = Ensure-Elevated
    if (-not $elevated) {
        return 0
    }

    $featureState = Get-HyperVFeatureState
    if ($featureState -ne 1) {
        Write-Host 'Hyper-V is not enabled yet. The installer will try to enable it now.'
        Enable-WindowsOptionalFeature -Online -FeatureName Microsoft-Hyper-V-All -All -NoRestart | Out-Null
        Write-Host 'Hyper-V feature was enabled. Please restart Windows and run install-max.bat again.'
        return 0
    }

    if ($PreflightOnly) {
        return (Invoke-Bootstrap @('-PreflightOnly'))
    }

    if ($ForceRecreate) {
        return (Invoke-Bootstrap @('-ForceRecreate'))
    }

    $vm = Get-VM -Name $VmName -ErrorAction SilentlyContinue
    if (-not $vm) {
        Write-Host 'MAX is not installed yet. Starting full installation.'
        return (Invoke-Bootstrap @())
    }

    Write-Host 'MAX VM already exists. Trying to refresh the installation first.'
    $refreshExit = Invoke-Bootstrap @()
    if ($refreshExit -eq 0) {
        Write-Host 'Refresh completed successfully.'
        return 0
    }

    Write-Host 'Existing VM could not be refreshed automatically. Starting full rebuild.'
    return (Invoke-Bootstrap @('-ForceRecreate'))
}

$exitCode = 0
try {
    $exitCode = [int](Invoke-Main)
} catch {
    $exitCode = 1
    Write-Host ''
    Write-Host ('Installation failed: {0}' -f $_.Exception.Message)
}

Wait-BeforeClose -ExitCode $exitCode
exit $exitCode
