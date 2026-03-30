# Hyper-V Scripts

For a normal Windows user, the recommended entry points are:

```bat
build-base-image.bat
install-max.bat
```

`build-base-image.bat` delegates to the seed repo to build the patched Ubuntu base image.

`install-max.bat` creates the Hyper-V VM from that image and prepares the MAX launcher.

Technical entry points (PowerShell as Administrator):

```powershell
.\scripts\hyperv\install.ps1 -NetAdapterName "Ethernet"
.\scripts\hyperv\bootstrap.ps1 -NetAdapterName "Ethernet"
```

If you want to check the host first without creating a VM, use:

```powershell
.\scripts\hyperv\install.ps1 -NetAdapterName "Ethernet" -PreflightOnly
```

## Dependency: ubuntu-server-ssh-seed

This project imports PowerShell functions from the
[ubuntu-server-ssh-seed](../../../ubuntu-server-ssh-seed) repo:

- `seed-common.ps1` — generic utilities (SSH, crypto, Hyper-V switches)
- `seed-vm.ps1` — `New-SeedVm` function (VM creation, config disk, SSH wait)

The seed repo is resolved via `SEED_REPO_PATH` env var, or as a sibling directory.

## Script Files

| File | Purpose |
|------|---------|
| `common.ps1` | Imports seed-common.ps1 + seed-vm.ps1, adds Get-XpraPath |
| `install.ps1` | Entry point: elevation, Hyper-V check, calls bootstrap.ps1 |
| `bootstrap.ps1` | Calls New-SeedVm, then provisions MAX via SSH |

## Hyper-V Switches

Every VM requires two Hyper-V virtual switches:

| Parameter | Default | Type | Purpose |
|-----------|---------|------|---------|
| `-SwitchName` | `onec-external` | External | Bound to physical NIC. Gives the VM LAN/internet via DHCP. Only one external switch per physical NIC is allowed — if one already exists, it is reused. |
| `-MgmtSwitchName` | `onec-mgmt` | Internal | Host-only management network for SSH. Static IPs, no dependency on router/DHCP. Multiple subnets can coexist on one switch. |

The default names (`onec-external`, `onec-mgmt`) come from the
[1c-ai-sandbox-client-server](https://github.com/SteelMorgan/1c-ai-sandbox-client-server)
project on the same host. Both projects share the same switches:
- A physical NIC can only have **one** external switch, so reusing avoids conflicts.
- The mgmt switch carries two subnets: `192.168.250.x` (onec-infra) and `192.168.251.x` (self-max-client).

If you run on a different machine or prefer different names:

```powershell
.\install-max.bat -SwitchName "MyExtSwitch" -MgmtSwitchName "MyMgmtSwitch"
```

## Deployment Layers

The project uses a three-layer approach. See `docs/architecture.md` for details.

| Layer | What | Built by | Contains |
|-------|------|----------|----------|
| 1. Seed (golden disk) | `seed-ubuntu-base.vhdx` | seed repo | Ubuntu + SSH + firstboot service |
| 2. Per-VM config | `state/vms/max-box/max-box-config.vhdx` | `New-SeedVm` | SSH key, xpra password, hostname, mgmt MAC |
| 3. Application | installed over SSH | `bootstrap.ps1` + `vm/provision.sh` | MAX, xpra, openbox, nftables |

The seed is universal — it can be reused for any number of VMs without rebuilding.
Application software can be updated over SSH without touching the seed.

## What Install Preflight Checks

The install preflight report checks:

- elevated PowerShell
- Windows edition suitability for Hyper-V
- Hyper-V PowerShell availability and feature state
- hardware virtualization and firmware state
- selected Hyper-V switch / physical NIC
- required commands (`ssh`, `scp`, `ssh-keygen`, `curl.exe`, `winget`)
- Windows Xpra client availability
- presence of the seed base VHDX
- seed repo accessibility
- writable state folders
- basic disk and memory conditions

## What Bootstrap Does (Layer 2 + 3)

Bootstrap applies per-VM config and installs application software:

1. Generates xpra password in `secrets/` (if not exists)
2. Calls `New-SeedVm` (from seed repo) which:
   - Generates SSH keypair in `secrets/ssh/<vm>/`
   - Copies seed VHDX to `state/vms/<vm>/`
   - Creates SEEDCFG config disk with firstboot.env + authorized_keys + xpra-password.txt
   - Creates/reuses Hyper-V VM, attaches disks, sets MACs
   - Starts VM, waits for SSH
3. Uploads `vm/` scripts, runs `vm/provision.sh` (installs MAX, xpra, etc.)
4. Applies `max-box.env` and enables `max-box.service`
5. Creates desktop shortcut `MAX Messenger`

## Red Text During Installation

During SSH provisioning (Layer 3), PowerShell may display red text in the console.
This is **not an error**. PowerShell treats any output to stderr as an error and
renders it in red. Linux tools (apt, dpkg, ssh) routinely write progress messages,
warnings, and informational output to stderr.

## Useful Flags

All scripts:

- `-NetAdapterName` (mandatory): physical NIC name (auto-detected by `.bat` launchers)
- `-SwitchName`: Hyper-V external switch name (default: `onec-external`)
- `-MgmtSwitchName`: Hyper-V internal management switch name (default: `onec-mgmt`)

Installer/bootstrap:

- `-PreflightOnly`: run checks only, do not create or change VM resources
- `-ForceRecreate`: remove the existing VM and its local VM artifacts, then build from scratch
- `-BaseImagePath`: use a different seed VHDX (default: auto-detect from seed repo artifacts)
