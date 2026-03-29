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

## Learning Process

1. Run a single user flow.
2. Keep outbound traffic allowed.
3. Record DNS lookups and new outbound connection attempts.
4. Group connections by timing and purpose.
5. Re-run the same flow with selected blocks.
6. Mark each destination as `core`, `media`, `updates`, `telemetry`, or `unknown`.

The current guest-side `learn` mode is a logging-friendly mode:

- outbound policy is `accept`
- new outbound flows are logged by nftables
- the result is evidence gathering, not final policy

## Enforcement Process

Only `core` and approved `media` endpoints should be allowed in v1.

`updates`, `telemetry`, and `unknown` should stay blocked until proven necessary.

The current guest-side `enforce` mode is:

- outbound policy `drop`
- DNS allowed when configured
- approved destination IPs allowed by port and protocol

## VPN And Proxy

### Why use them

A VPN or proxy gives the VM a separate exit path to the internet.

That means MAX sees:

- the VPN or proxy public IP
- not the user's regular home or office public IP

It also gives one more place where traffic can be filtered or logged.

### What it protects

- reduces direct exposure of the user's normal public IP
- can separate MAX traffic from all other traffic
- can add another logging and blocking point

### What it does not protect

- does not stop MAX from seeing messages and files that the user sends
- does not stop MAX from fingerprinting the guest itself
- does not replace the need for a guest firewall

### Simpler option

Start without VPN or proxy:

- lower setup cost
- fewer moving parts
- easier first version

### Stronger option

Add later:

- WireGuard inside the guest
- a dedicated SOCKS or HTTPS proxy
- or a separate firewall/VLAN path

That is stronger, but more work to automate and support.
