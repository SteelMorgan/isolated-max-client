# CLAUDE.md

## Project: self-max-client

Isolated execution environment for MAX messenger on Windows via Hyper-V VM.

## What This Is

A Windows installer that creates a locked-down Ubuntu VM running MAX messenger.
The VM exports its window back to Windows via xpra, so MAX appears as a regular
desktop app but cannot access host files, clipboard, network, or hardware.

## Architecture: Three Layers

### Layer 1: Seed Image (Golden Disk)

`build-base-image.bat` -> `scripts/hyperv/build-base-image.ps1`

A universal, reusable Ubuntu 24.04 base image. Contains ONLY the OS and
first-boot mechanism. No application software, no secrets, no machine-specific config.

How it's built:
1. Downloads official Ubuntu 24.04 live-server ISO
2. Docker repackages it with autoinstall config + postinstall files
3. Temporary Hyper-V VM boots from the patched ISO -> unattended install
4. `postinstall.sh` installs firstboot service, hardens SSH, clears machine state
5. VHDX saved to `artifacts/max-ubuntu-base.vhdx`

Seed contents: Ubuntu, openssh-server, sudo.
NOT in seed: MAX, xpra, openbox, nftables, SSH keys, passwords.

### Layer 2: Per-VM Config (MAXCFG Disk)

`bootstrap.ps1` creates a 64MB FAT32 VHDX with label `MAXCFG`:
- `firstboot.env` — hostname, admin user, network mode, mgmt IP/MAC
- `authorized_keys` — SSH public key
- `xpra-password.txt` — xpra auth password

On first boot, `max-firstboot.service` reads MAXCFG and configures
hostname, SSH keys, systemd-networkd (mgmt static IP + LAN DHCP).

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
scripts/hyperv/    Windows-side PowerShell (build, install, bootstrap, launch)
scripts/iso/       ISO remaster Dockerfile
scripts/cloud-init/ Ubuntu autoinstall template (autoinstall-user-data.yaml)
vm/                Guest-side Linux scripts (provision, runtime, env config)
image-builder/     Postinstall + firstboot scripts embedded in seed
docs/              Architecture, network classification, flows, traffic report
artifacts/         Built VHDX + manifest (gitignored except README)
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
.\build-base-image.bat -SwitchName "MyExtSwitch" -MgmtSwitchName "MyMgmtSwitch"
```

### MAC addresses and interface matching

- Deterministic MACs computed from VM name + switch name via SHA256
- Format: `00:15:5D` (Hyper-V OUI) + 3 bytes from hash
- Ubuntu autoinstall and guest systemd-networkd match interfaces **by MAC**, not by name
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
- SSH: key-only, no root, no forwarding
- xpra: file transfer, webcam, printing, URL opening all disabled
- IPv6 disabled, fixed hostname/locale/timezone
- Default network mode: `enforce` (outbound default-deny with subnet allowlist)

## Development Rules

- Never commit secrets, SSH keys, downloaded ISOs, or generated state
- Prefer Hyper-V PowerShell scripts over manual GUI
- Prefer patched base image over cloud-init (cloud-init is unreliable on Hyper-V)
- Keep seed minimal: Ubuntu base + SSH + firstboot service only
- Application packages belong in `vm/provision.sh`, not in the seed
- Record installed packages in provision.sh immediately when discovered
- All fixes must be reproducible — edit scripts, not just the live VM
- If a change weakens isolation, document it explicitly
- User-facing docs assume a non-technical Windows user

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

# 3. Launch MAX (or use desktop shortcut)
powershell -File scripts\hyperv\launch-max.ps1
```

## Testing Scope (v1)

Must work: login, chats, text messages, images, files, voice message playback.
Out of scope: voice calls, video calls, mic/webcam access.
