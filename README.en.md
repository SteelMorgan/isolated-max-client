# MAX In A Separate Virtual Machine

Russian version: [README.md](README.md)

This project is for running MAX inside a dedicated Hyper-V virtual machine instead of directly on Windows.

The primary deployment strategy is now:

- Windows only runs the installer and the MAX window
- MAX itself runs inside a Debian VM
- the Debian base system is prepared ahead of time as a patched image
- first boot reads a small config disk with machine-specific settings and SSH keys

This replaces the older Hyper-V `cloud-init` path, which proved too fragile in practice.

## Primary Direction

The main deployment flow is now:

1. Build a custom Debian installer ISO locally through Docker remastering.
2. Use that ISO to install a clean Debian system into a temporary Hyper-V VM.
3. Keep the resulting `VHDX` as our own reusable base image.
4. Let the Windows installer create the real user VM from that `VHDX`.
5. Attach a small config disk with hostname, SSH key, and local settings.
6. Let the guest apply those settings through its own first-boot logic.

Docker is used here as a build tool, not as the user's day-to-day runtime.

## Why We Are Leaving cloud-init Behind

The old combination of:

- Debian NoCloud image
- Hyper-V
- `CIDATA` seed disk
- automated SSH wait

turned out to be too brittle. The VM could boot but still fail to apply `cloud-init`, which then broke hostname setup, SSH access, and automation.

## Current Scope

Version 1 is still focused on:

- text messages
- images
- file sending and receiving

Voice and video remain out of scope.

## Project Layout

- `AGENTS.md`: project rules
- `docs/architecture.md`: target architecture
- `docs/patched-image.md`: patched-image and first-boot design
- `scripts/iso/`: Docker remastering for the Debian installer ISO
- `image-builder/max-debian-base/files/`: first-boot and postinstall files embedded into the base image
- `scripts/hyperv/`: Windows installer and Hyper-V scripts
- `vm/`: guest-side MAX and network-mode scripts


