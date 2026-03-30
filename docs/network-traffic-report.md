# Network Traffic Report — MAX Learn Mode

**Date**: 2026-03-30
**Mode**: `learn` (all outbound allowed, all new connections logged)
**Source**: `journalctl -k | grep maxbox-out` on VM `max-box` (192.168.251.2)

## Summary

All traffic is TCP/443 (HTTPS) unless noted otherwise. MAX communicates
exclusively with VK infrastructure and standard Ubuntu/Canonical services.
No unexpected or suspicious destinations were observed.

## MAX / VK Services (required for enforce mode)

| IP | Owner | Likely Service | Port |
|----|-------|----------------|------|
| 155.212.204.68 | VK (LLC VK) | MAX backend | 443 |
| 155.212.204.71 | VK | MAX backend | 443 |
| 155.212.204.90 | VK | MAX backend | 443 |
| 155.212.204.134 | VK | MAX backend | 443 |
| 155.212.204.142 | VK | MAX backend | 443 |
| 155.212.204.150 | VK | MAX backend | 443 |
| 155.212.204.194 | VK | MAX backend (web.max.ru range) | 443 |
| 130.49.228.32 | VK (LLC VK) | MAX/VK service | 443 |
| 130.49.231.21 | VK | MAX/VK service | 443 |
| 5.101.40.2 | VK (Odnoklassniki infra) | OK/VK shared CDN | 443 |
| 5.101.40.41 | VK (Odnoklassniki infra) | OK/VK shared CDN | 443 |
| 217.20.152.213 | VK — okcdn.ru | CDN (media/files) | 443 |
| 217.20.156.179 | VK — odnoklassniki.ru | CDN (media/files) | 443 |
| 151.101.130.49 | Fastly CDN | VK content via Fastly | 443 |
| 151.101.194.49 | Fastly CDN | VK content via Fastly | 443 |
| 34.244.58.147 | AWS eu-west-1 | VK service (required — MAX won't connect without it) | 443 |

### Current allowlist domains → resolved IPs (at time of report)

```
download.max.ru   → 155.212.204.5, .74, .140
max.ru            → 155.212.204.74, .5, .140
web.max.ru        → 155.212.204.193, .143, .78
platform-api.max.ru → 155.212.204.7, .75
botapi.max.ru     → 155.212.204.135, .76
```

**Note**: MAX uses IPs beyond what these domains resolve to. VK rotates IPs
across the 155.212.204.0/24, 130.49.0.0/16, 5.101.40.0/24, and 217.20.0.0/16
ranges. The allowlist must include extra IPs or subnets observed in traffic.

## Ubuntu / Canonical (OS services, not needed for MAX)

| IP | Reverse DNS | Service | Port |
|----|-------------|---------|------|
| 185.125.188.58 | api.snapcraft.io | Snap store | 443 |
| 185.125.189.224 | api.launchpad.net | Launchpad | 443 |
| 185.125.190.23 | esm-content-cache-1.ps5.canonical.com | Ubuntu ESM | 443 |
| 185.125.190.75 | esm-content-cache-3.ps5.canonical.com | Ubuntu ESM | 443 |
| 185.125.190.82 | ubuntu-mirror-2.ps5.canonical.com | APT mirror | 80 |
| 91.189.91.83 | ubuntu-mirror-3.ps6.canonical.com | APT mirror | 80 |
| 213.180.204.183 | mirror.yandex.ru | APT mirror (RU) | 80 |
| 185.125.190.58 | prod-ntp-5.ntp1.ps5.canonical.com | NTP | UDP/123 |

These are triggered by `apt update`, snapd, and systemd-timesyncd.
**Not required** for MAX to function. Can be blocked in enforce mode,
but apt updates will stop working (acceptable for locked-down VM).

## Infrastructure / xpra

| IP | Reverse DNS | Service | Port |
|----|-------------|---------|------|
| 78.129.163.65 | xpra.org | xpra apt repo | 443 |

Only needed during provisioning (`apt install xpra`). Not needed at runtime.

## Multicast / Local (noise, not routable)

| IP | Protocol | Purpose |
|----|----------|---------|
| 224.0.0.22 | IGMP (proto 2) | IGMP membership report |
| 224.0.0.251 | UDP/5353 | mDNS (Avahi/systemd-resolved) |
| 239.255.255.250 | UDP/3702 | WS-Discovery (Hyper-V integration) |

Non-routable. Harmless. Will be silently dropped by `enforce` mode.

## DNS

| IP | Service | Port |
|----|---------|------|
| 8.8.8.8 | Google Public DNS | UDP/53 |

Used by systemd-resolved. The firewall allows DNS to nameservers
from `/etc/resolv.conf`. In enforce mode DNS is still needed for
domain resolution in the allowlist.

---

## Recommendations for Enforce Mode

### Allowlist by hostname (MAX_ALLOW_HOSTS)

Current:
```
download.max.ru,max.ru,web.max.ru,platform-api.max.ru,botapi.max.ru
```

These cover the 155.212.204.x range via DNS resolution, but MAX also
contacts IPs in other VK ranges that don't reverse-resolve to `*.max.ru`.

### Additional IPs needed (MAX_ALLOW_IPS)

```
130.49.228.32,130.49.231.21
5.101.40.2,5.101.40.41
151.101.130.49,151.101.194.49
217.20.152.213,217.20.156.179
34.244.58.147
```

Or use broader CIDR ranges to handle IP rotation:
```
130.49.0.0/16      — VK infra
5.101.40.0/24      — VK/OK CDN
151.101.0.0/16     — Fastly (VK CDN)
217.20.128.0/17    — OK CDN
```

**Trade-off**: broader CIDRs are more resilient to IP rotation but
reduce granularity of the whitelist. Individual IPs may break when
VK rotates infrastructure.

### What to NOT allow

- Canonical/Ubuntu services (185.125.x, 91.189.x, 213.180.x) — not needed for MAX
- xpra.org (78.129.163.65) — only needed during install
- Multicast (224.x, 239.x) — dropped automatically
- NTP (185.125.190.58:123) — optional, VM clock syncs via Hyper-V integration
