# Architecture

## Main Idea

MAX runs inside a small Ubuntu virtual machine in Hyper-V.

Windows is only the host. The app itself does not run on Windows.

The user sees the app window on Windows through `xpra`.

## Three-Layer Deployment

The deployment is split into three distinct layers:

### Layer 1: Seed Image (Golden Disk)

A universal Ubuntu 24.04 base image (`artifacts/max-ubuntu-base.vhdx`) that contains only the OS and the first-boot mechanism. No application software, no user keys, no machine-specific config.

Built once by `build-base-image.bat`. Can be reused for any number of VMs.

**What the seed contains:**
- Ubuntu Server 24.04 (minimal)
- openssh-server, sudo, ca-certificates, curl, ufw
- `max-firstboot.service` + `max-firstboot.sh` — a one-shot systemd service
- SSH hardening (key-only, no root, no forwarding)
- Generic DHCP network config as fallback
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
- xpra (remote display server)
- openbox (window manager)
- nftables (firewall)
- Hyper-V integration tools (`linux-tools-virtual`, `linux-cloud-tools-virtual`)
- Runtime dependencies: dbus-x11, fonts, xauth, locales

**What provision.sh configures:**
- `max-box.service` — systemd service that runs `start-max-box.sh`
- `/etc/max-box/max-box.env` — runtime config (network mode, allowlist, xpra settings)
- SSH hardening (redundant with seed, ensures consistency)
- IPv6 disabled via sysctl

## Why This Design

| Concern | Solution |
|---------|----------|
| Isolation | Hyper-V VM — no shared folders, clipboard, USB, audio |
| Reproducibility | Seed image built from ISO, deterministic and cacheable |
| Portability | Seed is universal — same VHDX for any machine |
| Security | Secrets never in the seed, only on per-VM config disk |
| Flexibility | Application layer can be updated via SSH without rebuilding seed |
| Predictability | No cloud-init dependency — firstboot service is simple shell script |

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

- **Management** (internal) — always reachable, static IPs, used for SSH
- **LAN** (external) — internet access for the VM via DHCP
- Deterministic MAC addresses computed from VM name + switch name via SHA256
- Interfaces matched by MAC in both autoinstall and systemd-networkd

## Network Modes

### Learn

Outbound traffic is allowed. All new connections are logged for classification.

### Enforce

Outbound traffic is default-deny. Only approved destinations from `MAX_ALLOW_HOSTS` are allowed.

## Runtime

`max-box.service` runs `start-max-box.sh` which:
1. Reads `/etc/max-box/max-box.env`
2. Resolves `MAX_ALLOW_HOSTS` to IPv4
3. Builds and applies nftables firewall rules
4. Starts xpra with MAX as child process (clipboard/files/audio/webcam disabled)

## What The VM Should Not Have

- Shared folders
- Shared clipboard
- Drag and drop
- Microphone, webcam, printer forwarding
- USB passthrough
- Bridged networking (use external switch with DHCP)
