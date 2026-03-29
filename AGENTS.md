# Project Rules

## Purpose

This repository builds an isolated way to run the MAX messenger on a Windows host.

The primary deployment target is now:

- Windows host
- Hyper-V
- prebuilt Debian base image prepared outside the installer
- one-shot PowerShell bootstrap on Windows
- dedicated Linux guest used only for MAX
- `xpra` seamless window export back to Windows

The old `cloud-init`-first Hyper-V path is no longer the preferred design. It may remain in the repository temporarily during migration, but new work should not depend on it as the main strategy.

## Security Goals

Changes in this project should preserve these goals:

- MAX must not run directly on the Windows host.
- MAX must not see host files, clipboard, browser state, or user profile data.
- The guest should use NAT and should not see the normal LAN directly.
- Network egress should move toward default-deny with explicit allow rules.
- Voice and video calling are out of scope for v1.
- The project should support two network modes:
  - `learn`: observe and classify network needs
  - `enforce`: allow only approved destinations

## Automation Goals

The preferred user experience is:

1. Run one Windows installer entry point.
2. The installer prepares all required local state.
3. The installer creates and boots the VM from a patched base image.
4. The guest applies first-boot settings from a simple config disk.
5. The installer connects through SSH only after the guest has configured itself.
6. The user opens MAX through `xpra`.

Manual guest setup should be avoided unless there is no reliable scripted path.

## Image Strategy

The preferred image strategy is:

- prepare a Debian base image reproducibly through Docker-based build tooling
- embed a project-controlled first-boot mechanism inside that image
- inject only machine-specific data at install time
- avoid relying on Hyper-V `cloud-init` datasource behavior as the primary setup path

## Local State

The repository may create local machine-specific data under ignored folders such as:

- `state/`
- `secrets/`
- generated config-drive artifacts
- downloaded source images
- local build outputs for patched images

Never commit generated SSH keys, per-machine config, downloaded images, or runtime logs.

## Documentation Style

User-facing documentation must assume a non-technical Windows user:

- use simple words
- explain what each step is for
- keep the happy-path short
- hide implementation detail unless it is needed for troubleshooting

## Implementation Notes

- Prefer Hyper-V scripts over manual GUI instructions.
- Prefer a patched Debian base image over runtime `cloud-init` customization.
- Keep the guest package set minimal: Debian base, SSH, `xpra`, `openbox`, MAX, firewall tooling.
- If a change weakens isolation for convenience, call it out explicitly in docs.
