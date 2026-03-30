# Network Classification

## Goal

We need a rule for deciding what MAX is allowed to access.

The rule is simple:

- necessary traffic stays
- optional traffic is disabled or blocked

## Necessary

Traffic is necessary if blocking it breaks one of the approved user flows:

- login
- text messaging
- image transfer
- file transfer
- voice message playback

Evidence should be repeatable.

One failed attempt is not enough. The same flow should fail again after the same block.

## Optional

Traffic is optional if it does not affect approved user flows.

Examples:

- update checks
- telemetry
- experiments
- crash upload
- recommendation feeds
- web content not required for chat delivery

## Completed Analysis

The learn-mode analysis was completed on 2026-03-30.
See [network-traffic-report.md](network-traffic-report.md) for the full report.

All observed traffic was classified and the enforce-mode allowlist was built
using CIDR subnets to handle VK IP rotation.

Key finding: all MAX traffic goes to VK-owned infrastructure (155.212.204.0/24,
130.49.0.0/16, 5.101.40.0/24, 217.20.128.0/17) plus Fastly CDN (151.101.0.0/16)
and one AWS instance (34.244.58.147) that is required for connectivity.

## Enforcement

The enforce mode uses subnet-based allowlists (`MAX_ALLOW_IPS`) instead of
hostname resolution. This is more reliable because:

- VK rotates IPs within subnets
- Hostname resolution at service start may not cover all IPs used during runtime
- Subnets are stable even when individual IPs change

DNS is allowed to upstream resolvers auto-detected from systemd-resolved.

## VPN And Proxy

### Why use them

A VPN or proxy gives the VM a separate exit path to the internet.

That means MAX sees:

- the VPN or proxy public IP
- not the user's regular home or office public IP

### What it protects

- reduces direct exposure of the user's normal public IP
- can separate MAX traffic from all other traffic

### What it does not protect

- does not stop MAX from seeing messages and files that the user sends
- does not stop MAX from fingerprinting the guest itself
- does not replace the need for a guest firewall

### Current status

v1 does not use VPN or proxy. Can be added later as WireGuard inside the guest,
a dedicated SOCKS/HTTPS proxy, or a separate firewall/VLAN path.
