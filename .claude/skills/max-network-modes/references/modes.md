# Modes Reference

## Scope

Version 1 supports:

- login
- text messaging
- images
- file transfer

Version 1 excludes:

- voice calls
- video calls
- microphone
- webcam
- VPN
- proxy

## Classification

Use these buckets:

- `core`: required for login, chat list, text send, text receive
- `media`: required for image or file transfer
- `updates`: package or app update traffic
- `telemetry`: analytics, metrics, crash upload, experiments
- `unknown`: not yet proven

## Evidence Standard

To mark a destination as required:

1. Run one user flow.
2. Observe the destination.
3. Block it or keep it absent from policy.
4. Re-run the same flow.
5. Confirm the flow fails or degrades in a repeatable way.

If the evidence is weak, keep the destination in `unknown`.

## Learn Mode Outputs

For each observed destination, record:

- hostname
- resolved IP if relevant
- port
- protocol
- first seen timestamp
- related user action
- tentative category
- confidence

## Enforce Mode Outputs

Policy should be grouped by intent:

- DNS
- core HTTPS
- media HTTPS

Avoid a policy that only says "allow this long list of hosts" without explaining why each group exists.

## Decision Rules

- Prefer smallest rule that keeps the tested flow working.
- Prefer blocking by default over guessing.
- Prefer re-testing one flow at a time.
- Prefer documented evidence over memory.
