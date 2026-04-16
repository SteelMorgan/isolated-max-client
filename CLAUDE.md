# CLAUDE.md

## Project: self-max-client

Isolated execution environment for MAX messenger on Windows via Hyper-V VM.

## What This Is

A Windows installer that creates a locked-down Ubuntu VM running MAX messenger.
The VM exports its window back to Windows via xpra, so MAX appears as a regular
desktop app but cannot access host files, clipboard, network, or hardware.

## Dependency: ubuntu-server-ssh-seed

This project depends on the [ubuntu-server-ssh-seed](../ubuntu-server-ssh-seed)
repo which provides the generic VM infrastructure:

- Seed base image builder (Ubuntu 24.04 + SSH + firstboot)
- PowerShell utilities (SSH, crypto, Hyper-V switch management)
- `New-SeedVm` function (VM creation, config disk, network, SSH wait)

The seed repo must be cloned next to this project (or set `SEED_REPO_PATH`).

## Architecture: Three Layers

### Layer 1: Seed Image (Golden Disk)

Built by the **seed repo** (`ubuntu-server-ssh-seed/build-base-image.bat`).
Consumer's `build-base-image.bat` delegates to the seed's script (admin user defaults to `seed`).

A universal, reusable Ubuntu 24.04 base image. Contains ONLY the OS and
first-boot mechanism. No application software, no secrets, no machine-specific config.

Output: `ubuntu-server-ssh-seed/artifacts/seed-ubuntu-base.vhdx`

### Layer 2: Per-VM Config (SEEDCFG Disk)

`bootstrap.ps1` calls `New-SeedVm` which creates a 64MB FAT32 VHDX
with label `SEEDCFG`:
- `firstboot.env` — SEED_HOSTNAME, SEED_ADMIN_USER, SEED_MGMT_IP/PREFIX/MAC
- `authorized_keys` — SSH public key
- `xpra-password.txt` — xpra auth password (consumer extra file)

On first boot, `seed-firstboot.service` reads SEEDCFG and configures
hostname, SSH keys, systemd-networkd (mgmt static IP + LAN DHCP).
Extra files (like xpra-password.txt) are copied to `/etc/seed-config/`.

### Layer 3: Application Software (SSH Provisioning)

`install-max.bat` -> `scripts/hyperv/install.ps1` -> `bootstrap.ps1`

After first boot, bootstrap connects via SSH and runs `vm/provision.sh`:
- Installs MAX, xpra (from xpra.org), openbox, nftables, gnome-keyring, Hyper-V tools
- Removes MAX's bundled libsecret (forces system libsecret for D-Bus compatibility)
- Disables gnome-keyring autostart/prompter (managed by start-max-box.sh)
- Configures `max-box.service` and `/etc/max-box/max-box.env`
- Creates desktop shortcut on Windows

Guest runtime: `vm/start-max-box.sh` runs as systemd service,
starts nftables firewall + gnome-keyring + xpra + MAX.

## Key Directories

```
scripts/hyperv/    Windows-side PowerShell (install, bootstrap)
  common.ps1         Imports seed-common.ps1 + seed-vm.ps1, adds Get-XpraPath
  bootstrap.ps1      Calls New-SeedVm then provisions MAX
  install.ps1        Entry point with elevation and Hyper-V checks
vm/                Guest-side Linux scripts (provision, runtime, env config)
docs/              Architecture, network classification, flows, traffic report
artifacts/         (gitignored) consumer artifacts if needed
state/             Per-machine runtime state (gitignored)
secrets/           SSH keys, passwords (gitignored)
```

## Networking

### Hyper-V switches

Each VM needs two Hyper-V virtual switches:

| Switch | Type | Purpose |
|--------|------|---------|
| External (`-SwitchName`) | External | Binds to a physical NIC, gives the VM LAN/internet access via DHCP. A physical NIC can only be bound to **one** external switch at a time — if a switch already exists for the same NIC, it is reused automatically. |
| Management (`-MgmtSwitchName`) | Internal | Host-only network for SSH management. Not routable, not dependent on DHCP/router. Multiple subnets can coexist on a single internal switch. |

Default switch names are `onec-external` and `onec-mgmt`. These names originate from the
[1c-ai-sandbox-client-server](https://github.com/SteelMorgan/1c-ai-sandbox-client-server)
project that runs on the same host machine. Both projects share the same physical switches
to avoid conflicts (one NIC = one external switch) and reduce clutter. The mgmt switch
carries two subnets: 192.168.250.x (onec-infra) and 192.168.251.x (self-max-client).

Override if your host has different switches or you run on a separate machine:
```powershell
.\install-max.bat -SwitchName "MyExtSwitch" -MgmtSwitchName "MyMgmtSwitch"
```

### MAC addresses and interface matching

- Deterministic MACs computed from VM name + switch name via SHA256
- Format: `00:15:5D` (Hyper-V OUI) + 3 bytes from hash
- Guest systemd-networkd matches interfaces **by MAC**, not by name
- This guarantees the correct NIC always gets the correct config (DHCP vs static mgmt)

### Management network

- Host IP: 192.168.251.1, VM IP: 192.168.251.2 (subnet /24)
- Always reachable from host regardless of LAN/DHCP state
- Used for SSH provisioning and xpra connection

### Parameters

- `-NetAdapterName` (mandatory) — physical NIC name for the external switch (auto-detected by .bat launchers)
- `-SwitchName` (default `onec-external`) — Hyper-V external switch name
- `-MgmtSwitchName` (default `onec-mgmt`) — Hyper-V internal management switch name

## Security Model

- MAX runs inside a Hyper-V VM, never on the host
- External switch for LAN, internal switch for management only
- No shared folders, USB, GPU passthrough
- Clipboard: VM-to-host only (host-to-VM permanently blocked)
- Audio: speaker on (VM-to-host for voice messages), microphone blocked
- SSH: key-only, no root, no forwarding; restricted to mgmt subnet
- xpra: bound to mgmt IP only, file transfer/webcam/printing/URL all disabled
- nftables input restricted to mgmt subnet (192.168.251.0/24)
- IPv6 disabled, fixed hostname/locale/timezone
- Default network mode: `enforce` (outbound default-deny with subnet allowlist)

## Development Rules

- Never commit secrets, SSH keys, downloaded ISOs, or generated state
- Prefer Hyper-V PowerShell scripts over manual GUI
- Keep seed minimal: Ubuntu base + SSH + firstboot service only
- Application packages belong in `vm/provision.sh`, not in the seed
- Record installed packages in provision.sh immediately when discovered
- All fixes must be reproducible — edit scripts, not just the live VM
- If a change weakens isolation, document it explicitly
- User-facing docs assume a non-technical Windows user
- Seed infrastructure changes go in `ubuntu-server-ssh-seed`, not here

## Network Modes

- **learn**: outbound ACCEPT, log all connections for classification
- **enforce**: outbound DROP, allow only subnets from `MAX_ALLOW_IPS`

Current enforce allowlist (CIDR subnets):
```
155.212.204.0/24   — VK (MAX backend)
130.49.0.0/16      — VK infrastructure
5.101.40.0/24      — VK/OK CDN
151.101.0.0/16     — Fastly CDN (VK content)
217.20.128.0/17    — OK CDN
34.244.58.147      — AWS (VK push service, required)
```

DNS: upstream servers auto-detected from systemd-resolved.

## Build & Run

```powershell
# 0. Check your physical NIC name (needed for external Hyper-V switch)
Get-NetAdapter -Physical

# 1. Build seed image (one-time, ~15 min, auto-detects NIC)
.\build-base-image.bat

# 2. Install VM from seed (auto-detects NIC)
.\install-max.bat

# 3. Start the VM in Hyper-V Manager, then open MAX via desktop shortcut
```

## Testing Scope (v1)

Must work: login, chats, text messages, images, files, voice message playback.
Out of scope: voice calls, video calls, mic/webcam access.
