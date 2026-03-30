# Project Rules

## Purpose

This repository builds an isolated way to run the MAX messenger on a Windows host.

The deployment target is:

- Windows host with Hyper-V
- Prebuilt Ubuntu 24.04 base image prepared via Docker ISO remastering
- One-shot PowerShell bootstrap on Windows
- Dedicated Linux guest used only for MAX
- `xpra` desktop mode — MAX appears as a regular Windows app window

## Security Goals

Changes in this project should preserve these goals:

- MAX must not run directly on the Windows host.
- MAX must not see host files, clipboard (host-to-VM direction), browser state, or user profile data.
- The guest uses an external Hyper-V switch (not bridged) for LAN/internet access.
- Network egress uses default-deny with explicit subnet allowlist (enforce mode).
- Clipboard works VM-to-host only. Host-to-VM is permanently blocked.
- Audio: speaker (VM-to-host) enabled for voice message playback. Microphone blocked.
- File transfer, webcam, printing, URL opening: all blocked in xpra.
- Voice and video calling are out of scope for v1.
- The project supports two network modes:
  - `learn`: observe and classify network needs (all outbound allowed + logged)
  - `enforce`: allow only approved subnets (default-deny)

## Automation Goals

The preferred user experience is:

1. Run `build-base-image.bat` once to prepare the universal base image.
2. Run `install-max.bat` to create VM, provision MAX, and create desktop shortcut.
3. Double-click the shortcut to use MAX.

Manual guest setup should be avoided unless there is no reliable scripted path.

## Image Strategy

- Prepare an Ubuntu 24.04 base image reproducibly through Docker-based ISO remastering
- Embed a project-controlled first-boot mechanism inside that image
- Inject only machine-specific data at install time via MAXCFG config disk
- Application software installed via SSH provisioning (Layer 3), not baked into the seed

## Local State

The repository may create local machine-specific data under ignored folders:

- `state/` — per-VM runtime state
- `secrets/` — SSH keys, xpra passwords
- `artifacts/` — built VHDX images
- `downloads/` — cached Ubuntu ISO

Never commit generated SSH keys, per-machine config, downloaded images, or runtime logs.

## Documentation Style

User-facing documentation must assume a non-technical Windows user:

- use simple words
- explain what each step is for
- keep the happy-path short
- hide implementation detail unless it is needed for troubleshooting

## Implementation Notes

- Prefer Hyper-V PowerShell scripts over manual GUI instructions.
- Prefer a patched base image over runtime cloud-init customization.
- Keep the guest package set minimal.
- If a change weakens isolation for convenience, call it out explicitly in docs.
- Record all installed packages in `vm/provision.sh` immediately when discovered.
- All fixes must be reproducible — edit scripts, not just the live VM.
