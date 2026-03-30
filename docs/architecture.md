# Architecture

## Main Idea

MAX runs inside a small Ubuntu 24.04 virtual machine in Hyper-V.

Windows is only the host. The app itself does not run on Windows.

The user sees the app window on Windows through `xpra`.

## Three-Layer Deployment

### Layer 1: Seed Image (Golden Disk)

A universal Ubuntu 24.04 base image (`artifacts/max-ubuntu-base.vhdx`) that contains
only the OS and the first-boot mechanism. No application software, no user keys,
no machine-specific config.

Built once by `build-base-image.bat`. Can be reused for any number of VMs.

**What the seed contains:**
- Ubuntu Server 24.04 (minimal)
- openssh-server, sudo, ca-certificates, curl
- `max-firstboot.service` + `max-firstboot.sh` — one-shot systemd service
- SSH hardening (key-only, no root, no forwarding)
- Generic DHCP network config as fallback
- systemd-networkd with MAC-based interface matching
- IPv6 disabled, locale C.UTF-8, timezone UTC

**What the seed does NOT contain:**
- MAX messenger or any application software
- SSH keys, passwords, or secrets
- Machine-specific hostname or network config
- xpra, openbox, nftables, or runtime dependencies

**How the seed is built:**
1. `build-base-image.ps1` downloads the official Ubuntu 24.04 live-server ISO
2. Docker repackages it with autoinstall config (`scripts/cloud-init/autoinstall-user-data.yaml`)
   and postinstall files (`image-builder/max-debian-base/files/`)
3. A temporary Hyper-V VM boots from the patched ISO — Ubuntu installs unattended
4. `postinstall.sh` runs during installation: installs firstboot service, hardens SSH,
   clears machine-specific state (machine-id, SSH host keys) for cloning
5. The VM shuts down, the resulting VHDX is saved as `artifacts/max-ubuntu-base.vhdx`

### Layer 2: Per-VM Config (MAXCFG Disk)

A small 64MB FAT32 VHDX (`max-box-config.vhdx`) with machine-specific data.
Created by `bootstrap.ps1` during installation. Attached to the VM as a second disk.

**Contents:**
| File | Purpose |
|------|---------|
| `firstboot.env` | Hostname, admin user, network mode, mgmt IP/MAC |
| `authorized_keys` | SSH public key for the admin user |
| `xpra-password.txt` | Password for xpra authentication |

On first boot, `max-firstboot.service` reads MAXCFG and applies the config:
- Sets hostname
- Creates/configures admin user with SSH key
- Generates systemd-networkd configs (mgmt static IP by MAC, LAN DHCP)
- Generates SSH host keys
- Marks completion in `/var/lib/max-firstboot.done`

### Layer 3: Application Software (SSH Provisioning)

After the VM boots and SSH is available, `bootstrap.ps1` uploads `vm/` scripts
and runs `vm/provision.sh` over SSH.

**What provision.sh installs:**
- MAX messenger (from `download.max.ru` apt repo)
- xpra (from `xpra.org` repo — Ubuntu ships v3.x, need v6.x for Windows client)
- openbox (window manager, maximizes MAX without decorations)
- nftables (firewall)
- gnome-keyring (Secret Service for MAX credential storage)
- Hyper-V integration tools (`linux-tools-virtual`, `linux-cloud-tools-virtual`)
- Runtime dependencies: dbus-x11, fonts, libsecret, libxcb, Qt6 support libs, xclip

**What provision.sh configures:**
- `max-box.service` — systemd service running `start-max-box.sh`
- `/etc/max-box/max-box.env` — runtime config (network mode, allowlist, xpra settings)
- Openbox: maximize all windows without decorations
- Removes MAX's bundled libsecret (forces system libsecret for D-Bus compatibility)
- Disables gnome-keyring autostart/prompter (managed by start-max-box.sh instead)
- SSH hardening, IPv6 disabled via sysctl

## Networking

Two Hyper-V virtual switches:

```
Windows Host                         Hyper-V VM (max-box)
+------------------+                 +--------------------------+
|                  |                 |                          |
| 192.168.251.1 ---+-- onec-mgmt ---+-- 192.168.251.2 (static)|
| (internal sw)    |                 |                          |
|                  |                 |                          |
| Physical NIC ----+-- onec-ext  ---+-- DHCP (LAN/internet)    |
| (Ethernet/WiFi)  |                 |                          |
+------------------+                 +--------------------------+
```

- **Management** (internal) — always reachable, static IPs, used for SSH and xpra
- **LAN** (external) — internet access for the VM via DHCP
- Deterministic MAC addresses computed from VM name + switch name via SHA256
- Interfaces matched by MAC in both autoinstall and systemd-networkd

## Network Modes

### Learn

Outbound policy: `accept`. All new connections logged by nftables with
prefix `maxbox-out`. Used during initial setup to discover which servers
MAX needs to function.

Analyze logs: `sudo journalctl -k | grep maxbox-out`

### Enforce

Outbound policy: `drop`. Only traffic to subnets listed in `MAX_ALLOW_IPS`
is allowed. DNS to upstream resolvers is also allowed.

Current allowlist (subnet-based to handle VK IP rotation):

| Subnet | Owner | Purpose |
|--------|-------|---------|
| 155.212.204.0/24 | VK | MAX backend servers |
| 130.49.0.0/16 | VK | VK infrastructure |
| 5.101.40.0/24 | VK/OK | CDN (media, files) |
| 151.101.0.0/16 | Fastly | CDN for VK content |
| 217.20.128.0/17 | OK | CDN (avatars, previews) |
| 34.244.58.147 | AWS | VK push service (required) |

DNS: upstream servers from systemd-resolved are auto-detected and allowed.

Switching modes: edit `NETWORK_MODE` in `/etc/max-box/max-box.env` on the VM,
then `sudo systemctl restart max-box`.

## Runtime

`max-box.service` runs `start-max-box.sh` which:
1. Reads `/etc/max-box/max-box.env`
2. Waits for systemd-resolved upstream DNS config
3. Resolves `MAX_ALLOW_HOSTS` to IPv4 (if any hostnames configured)
4. Passes through CIDR subnets from `MAX_ALLOW_IPS`
5. Builds and applies nftables firewall rules
6. Starts gnome-keyring-daemon (unlocked, for MAX credential storage)
7. Starts xpra desktop session with:
   - MAX as child process (inside openbox WM)
   - Clipboard: VM-to-host only
   - Audio: speaker on (VM-to-host), microphone off
   - File transfer, webcam, printing: disabled

## xpra Channel Security

| Channel | Direction | Status |
|---------|-----------|--------|
| Clipboard | VM → host | Enabled |
| Clipboard | Host → VM | Blocked |
| Audio (speaker) | VM → host | Enabled |
| Microphone | Host → VM | Blocked |
| File transfer | Both | Blocked |
| Webcam | Host → VM | Blocked |
| Printing | Both | Blocked |
| URL opening | Both | Blocked |

## What The VM Should Not Have

- Shared folders
- Drag and drop
- USB passthrough
- Bridged networking (use external switch with DHCP)
- GPU passthrough
