# VM Guest Scripts

Scripts that run **inside** the VM, uploaded and executed over SSH by `bootstrap.ps1`.

This is Layer 3 of the deployment — application software installed on top of the seed image.

## Files

| File | Purpose |
|------|---------|
| `provision.sh` | Installs MAX, xpra, openbox, nftables and configures services |
| `start-max-box.sh` | Runtime entry point: builds firewall, starts xpra + MAX |
| `max-box.service` | Systemd unit that runs `start-max-box.sh` |
| `max-box.env.example` | Template for `/etc/max-box/max-box.env` |

## How provisioning works

`bootstrap.ps1` copies this entire directory into the VM via SCP, then runs:

```bash
sudo ~/max-bootstrap/vm/provision.sh
```

This installs:
- MAX messenger from `download.max.ru` apt repository
- xpra, openbox, nftables, Hyper-V integration tools
- Runtime dependencies (dbus-x11, fonts, xauth, locales)

Then applies `max-box.env` config and enables `max-box.service`.

## Guest OS requirements

- Ubuntu Server 24.04 (from seed image)
- 2 vCPU, 4 GB RAM, 24+ GB disk
- Hostname: `max-box`, timezone: Europe/Moscow, locale: C.UTF-8

## Configuration

Edit `/etc/max-box/max-box.env`:

| Variable | Default | Purpose |
|----------|---------|---------|
| `NETWORK_MODE` | `learn` | `learn` = allow all + log, `enforce` = allowlist only |
| `MAX_ALLOW_HOSTS` | `download.max.ru,...` | Comma-separated hostnames for enforce mode |
| `XPRA_PORT` | `14500` | Port for xpra connections |
| `XPRA_BIND_ADDRESS` | `0.0.0.0` | Bind address for xpra |
| `XPRA_PASSWORD` | (set by bootstrap) | Password for xpra authentication |
| `ALLOW_DNS` | `1` | Allow outbound DNS |
| `ALLOW_HTTPS` | `1` | Allow outbound HTTPS (443/tcp) |
| `ALLOW_HTTP` | `0` | Allow outbound HTTP (80/tcp) |

## Security model

`start-max-box.sh` does three things before launching MAX:

1. Resolves `MAX_ALLOW_HOSTS` to IPv4 addresses
2. Builds a default-drop nftables firewall (in enforce mode)
3. Starts xpra with all desktop-sharing features disabled

Disabled in xpra: clipboard, file transfer, audio, webcam, printer, URL opening.

## Updating MAX

To update MAX without rebuilding the seed:

```bash
ssh -i secrets/ssh/max-box/id_ed25519 max@192.168.251.2
sudo apt update && sudo apt upgrade -y max
sudo systemctl restart max-box.service
```
