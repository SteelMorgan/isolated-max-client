$ErrorActionPreference = 'Stop'

# Import generic seed utilities
$script:SeedRepo = $env:SEED_REPO_PATH
if (-not $script:SeedRepo) {
    $script:SeedRepo = Join-Path (Split-Path (Split-Path (Split-Path $PSScriptRoot))) 'ubuntu-server-ssh-seed'
}
if (-not (Test-Path $script:SeedRepo)) {
    throw "Seed repo not found at '$($script:SeedRepo)'. Set SEED_REPO_PATH or clone ubuntu-server-ssh-seed next to this project."
}
. (Join-Path $script:SeedRepo 'scripts\hyperv\seed-common.ps1')
. (Join-Path $script:SeedRepo 'scripts\hyperv\seed-vm.ps1')

# --- MAX-specific utilities ---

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

function Get-SeedRepoPath {
    return $script:SeedRepo
}
