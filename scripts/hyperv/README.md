# Hyper-V Scripts

For a normal Windows user, the recommended entry points are:

```bat
build-base-image.bat
install-max.bat
```

`build-base-image.bat` prepares the patched Ubuntu base image.

`install-max.bat` creates the Hyper-V VM from that image and prepares the MAX launcher.

Technical entry points (PowerShell as Administrator):

```powershell
.\scripts\hyperv\build-base-image.ps1 -NetAdapterName "Ethernet"
.\scripts\hyperv\install.ps1 -NetAdapterName "Ethernet"
.\scripts\hyperv\bootstrap.ps1 -NetAdapterName "Ethernet"
```

If you want to validate only the Docker remaster stage without Hyper-V, use:

```powershell
.\scripts\hyperv\build-base-image.ps1 -NetAdapterName "Ethernet" -IsoOnly
```

If you want to check the host first without creating a VM, use:

```powershell
.\scripts\hyperv\install.ps1 -NetAdapterName "Ethernet" -PreflightOnly
```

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
.\build-base-image.bat -SwitchName "MyExtSwitch" -MgmtSwitchName "MyMgmtSwitch"
```

## Deployment Layers

The project uses a three-layer approach. See `docs/architecture.md` for details.

| Layer | What | Built by | Contains |
|-------|------|----------|----------|
| 1. Seed (golden disk) | `artifacts/max-ubuntu-base.vhdx` | `build-base-image.bat` | Ubuntu + SSH + firstboot service |
| 2. Per-VM config | `state/vms/max-box/max-box-config.vhdx` | `bootstrap.ps1` | SSH key, xpra password, hostname, mgmt MAC |
| 3. Application | installed over SSH | `bootstrap.ps1` + `vm/provision.sh` | MAX, xpra, openbox, nftables |

The seed is universal — it can be reused for any number of VMs without rebuilding.
Application software can be updated over SSH without touching the seed.

## Seed Image Build

The seed builder (`build-base-image.ps1`) does this:

1. Downloads the official Ubuntu Server 24.04 live-server ISO
2. Builds a Docker ISO-remaster image locally (xorriso + grub)
3. Renders `scripts/cloud-init/autoinstall-user-data.yaml` with deterministic MACs
4. Embeds `image-builder/max-debian-base/files/` (postinstall.sh, firstboot service) into the ISO
5. Boots a temporary Hyper-V VM from the patched ISO
6. Ubuntu installs itself unattended (~10-15 min)
7. `postinstall.sh` runs during install: installs firstboot, hardens SSH, clears machine state
8. Resulting VHDX saved to `artifacts/max-ubuntu-base.vhdx`

The intermediate patched ISO is cached in `downloads/_iso-cache/` by content hash.

## What Install Preflight Checks

The install preflight report checks:

- elevated PowerShell
- Windows edition suitability for Hyper-V
- Hyper-V PowerShell availability
- Hyper-V feature state
- hardware virtualization and firmware state
- selected Hyper-V switch
- required commands (`ssh`, `scp`, `ssh-keygen`, `curl.exe`, `winget`)
- Windows Xpra client availability
- presence of the patched base VHDX
- writable state and artifact folders
- basic disk and memory conditions

## What Bootstrap Does (Layer 2 + 3)

Bootstrap applies per-VM config and installs application software:

1. Generates SSH keypair in `secrets/ssh/<vm>/` (if not exists)
2. Generates random xpra password in `secrets/` (if not exists)
3. Copies seed VHDX from `artifacts/` to `state/vms/<vm>/`
4. Creates MAXCFG config VHDX (FAT32, 64MB) with:
   - `firstboot.env` (hostname, admin user, network mode, mgmt MAC/IP)
   - `authorized_keys` (SSH public key)
   - `xpra-password.txt`
5. Creates Hyper-V VM, attaches both disks
6. Sets deterministic MACs, firmware settings, starts VM
7. Waits for first-boot completion and SSH availability
8. Uploads `vm/` scripts, runs `vm/provision.sh` (installs MAX, xpra, etc.)
9. Applies `max-box.env` and enables `max-box.service`
10. Creates desktop shortcut `MAX Messenger`

## Red Text During Installation

During SSH provisioning (Layer 3), PowerShell may display red text in the console.
This is **not an error**. PowerShell treats any output to stderr as an error and
renders it in red. Linux tools (apt, dpkg, ssh) routinely write progress messages,
warnings, and informational output to stderr — for example, apt's download progress,
dpkg's configuration notices, or SSH's host key messages. The installation is working
correctly as long as it continues to the next step.

## Useful Flags

All scripts:

- `-NetAdapterName` (mandatory): physical NIC name (auto-detected by `.bat` launchers)
- `-SwitchName`: Hyper-V external switch name (default: `onec-external`)
- `-MgmtSwitchName`: Hyper-V internal management switch name (default: `onec-mgmt`)

Builder:

- `-IsoOnly`: build only the patched Ubuntu installer ISO and stop before Hyper-V
- `-RefreshSource`: re-download the Ubuntu installer ISO
- `-RebuildBuilder`: rebuild the Docker ISO builder image without cache
- `-ForceRecreate`: recreate the temporary Hyper-V build VM and its disk

Installer/bootstrap:

- `-PreflightOnly`: run checks only, do not create or change VM resources
- `-ForceRecreate`: remove the existing VM and its local VM artifacts, then build from scratch
- `-BaseImagePath`: use a different patched base VHDX instead of `artifacts/max-ubuntu-base.vhdx`



