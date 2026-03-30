# MAX In An Isolated Virtual Machine

Russian version: [README.md](README.md)

This project runs the MAX messenger inside an isolated Hyper-V virtual machine.
MAX runs in Ubuntu, and its window is exported back to Windows via xpra —
the user sees MAX as a regular Windows app, but it has no access to host files,
network, clipboard, or devices.

## Quick Start

### Prerequisites

- Windows 10/11 Pro with Hyper-V enabled
- Docker Desktop (only needed for building the base image)
- Physical network adapter (Ethernet or WiFi)
- [Xpra for Windows](https://xpra.org/)
- [ubuntu-server-ssh-seed](../ubuntu-server-ssh-seed) repo cloned next to this project

### Setup

This project depends on the [ubuntu-server-ssh-seed](../ubuntu-server-ssh-seed)
repo for building the base Ubuntu image. Clone it **next to** this project:

```
My Projects/
  self-max-client/              ← this repo
  ubuntu-server-ssh-seed/       ← seed repo (clone here)
```

If the seed repo is elsewhere, set the `SEED_REPO_PATH` environment variable.

### Build and Install

```powershell
# 0. Check your network adapter name
Get-NetAdapter -Physical

# 1. Build the base image (one-time, ~15 minutes, requires Docker)
.\build-base-image.bat

# 2. Install VM with MAX
.\install-max.bat

# 3. Start the VM in Hyper-V Manager, then open MAX via the desktop shortcut
```

A desktop shortcut is created during installation — just double-click it.

> **Note:** Red text may appear in the console during installation.
> This is not an error — PowerShell renders SSH stderr output in red,
> even for normal warnings.

## Architecture

Three-layer deployment:

1. **Seed Image** — Universal Ubuntu 24.04 base with OS + first-boot mechanism only (built by seed repo)
2. **Config Disk (SEEDCFG)** — Per-VM: hostname, SSH key, xpra password
3. **SSH Provisioning** — Installs MAX, xpra, openbox, nftables over SSH

Details: [docs/architecture.md](docs/architecture.md)

## Security Model

- MAX runs inside a Hyper-V VM, never on the host
- External IP is visible to MAX servers (can be routed through a VPN/tunnel, but not implemented in this project)
- Clipboard: VM-to-host only (host-to-VM blocked)
- Audio: playback only (VM-to-host), microphone blocked
- File transfer, webcam, printing: all blocked
- SSH: key-only, no root, no forwarding; restricted to mgmt subnet
- xpra: bound to mgmt IP only (192.168.251.2)
- Network: default-deny firewall with subnet allowlist (enforce mode)
- IPv6 disabled

## Network Modes

- **learn**: all outbound allowed, new connections logged for analysis
- **enforce**: outbound default-deny, only allowlisted subnets permitted

Current allowlist: VK infrastructure subnets covering MAX backend, CDN,
and push services. See [docs/network-traffic-report.md](docs/network-traffic-report.md).

> **Note:** the current allowlist was built by observing traffic from a specific
> MAX build. VK may change server IPs over time — if MAX stops connecting,
> temporarily switch to `learn` mode, collect traffic, identify the new subnets,
> and update `MAX_ALLOW_IPS` in `/etc/max-box/max-box.env`.

**DNS in enforce mode:** outbound default-deny blocks DNS too, creating a
chicken-and-egg problem. The solution (in `start-max-box.sh`): on startup,
the service waits for `systemd-resolved` to learn the upstream DNS servers,
then adds them to nftables before applying the deny policy. Provider/router
DNS servers are whitelisted automatically — no manual configuration needed.

## Supported Features (v1)

Works: login, text messages, images, files, voice message playback, clipboard VM-to-host.

Not supported: voice calls, video calls, microphone, webcam, host-to-VM clipboard.
