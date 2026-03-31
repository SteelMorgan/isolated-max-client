# Handoff

> **Historical document.** This was the initial design brief from the GPT-based session
> that started this project. The actual implementation differs in several ways:
> Ubuntu 24.04 is used instead of Debian 12, clipboard (VM-to-host) and audio
> (speaker) are enabled, and the enforce-mode allowlist uses CIDR subnets.
> See [CLAUDE.md](CLAUDE.md) and [docs/architecture.md](docs/architecture.md)
> for the current state.

## Goal

Run the Russian MAX messenger in the most constrained practical environment possible, while keeping daily PC usage convenient from a Windows host.

The user does not trust the client and wants to minimize:

- host fingerprinting
- visibility into the host desktop and files
- visibility into the real local network
- unrestricted outbound network access
- access to local devices and integrations

The user still needs a usable desktop-like experience from Windows.

## Decision

We moved from `Docker-first` to `VM-first`.

Reason:

- Docker is useful, but for an untrusted GUI client it still shares the host kernel.
- A VM provides a separate kernel and synthetic hardware.
- A VM is better for hiding the real host environment and cutting access to LAN, clipboard, devices, and host integrations.
- For usability on Windows, the preferred UX is `xpra` seamless mode so MAX appears close to a normal app window.

## Current repository state

Main VM-first files already added:

- [`README.md`](/workspaces/work/repos/Global%20Projects/self-max-client/README.md)
- [`vm/README.md`](/workspaces/work/repos/Global%20Projects/self-max-client/vm/README.md)
- [`vm/provision.sh`](/workspaces/work/repos/Global%20Projects/self-max-client/vm/provision.sh)
- [`vm/start-max-box.sh`](/workspaces/work/repos/Global%20Projects/self-max-client/vm/start-max-box.sh)
- [`vm/max-box.service`](/workspaces/work/repos/Global%20Projects/self-max-client/vm/max-box.service)
- [`vm/max-box.env.example`](/workspaces/work/repos/Global%20Projects/self-max-client/vm/max-box.env.example)

Older Docker fallback is still present:

- [`Dockerfile`](/workspaces/work/repos/Global%20Projects/self-max-client/Dockerfile)
- [`entrypoint.sh`](/workspaces/work/repos/Global%20Projects/self-max-client/entrypoint.sh)

## What was verified

Official Linux installation source:

- <https://download.max.ru/linux-repos>

Observed package metadata:

- Debian package name: `max`
- Latest visible version during this session: `26.10.0`
- Debian repo path found at `https://download.max.ru/linux/deb`

Public GitHub org checked:

- <https://github.com/orgs/max-messenger/repositories>

Public repos visible during this session:

- `max-ui`
- `max-bot-api-client-ts`
- `max-bot-api-client-java`
- `max-bot-sdk-java`
- `max-bot-api-client-go`
- `max-botapi-python`

Important findings:

- `max-ui` looks like a UI-kit, not the actual desktop client.
- Public repos do not expose a complete desktop-client network map.
- They do expose at least these MAX-related endpoints:
  - `platform-api.max.ru`
  - `botapi.max.ru`

Primary source references used:

- <https://raw.githubusercontent.com/max-messenger/max-bot-api-client-ts/main/src/core/network/api/client.ts>
- <https://raw.githubusercontent.com/max-messenger/max-botapi-python/main/maxapi/connection/base.py>

## Threat model summary

We did not assume a benign client.

The practical goal is not “the app learns nothing” because that is impossible for a working messenger.

The practical target is:

- MAX sees only a dedicated synthetic guest environment
- MAX sees only its own VM files
- MAX has no direct visibility into the Windows host
- MAX cannot probe the real LAN directly
- MAX can only egress to an explicit allowlist, ideally through a dedicated VPN or proxy

What MAX can still inevitably learn if it works:

- the egress public IP of the VM or proxy/VPN
- timing and latency properties of that path
- the exact destinations it is allowed to reach
- the synthetic desktop characteristics
- any user content explicitly given to the service

## Intended final architecture

Windows host:

- Hyper-V, VirtualBox, or VMware
- native `xpra` client

Guest VM:

- Debian 12
- dedicated VM only for MAX
- NAT networking, not bridged by default
- no shared folders
- no clipboard sync
- no drag and drop
- no audio, microphone, webcam, USB, printer, or GPU passthrough unless explicitly enabled later
- fixed hostname `max-box`
- fixed locale `C.UTF-8`
- fixed timezone `Europe/Moscow`

Inside guest:

- install official MAX Linux package
- run MAX as dedicated `max` user
- run `xpra` with MAX as child
- disable `xpra` clipboard, file transfer, URL opening, webcam, audio forwarding
- apply default-drop `nftables`
- optionally force all traffic through dedicated VPN or proxy

## Start allowlist

The current starting host allowlist is:

- `download.max.ru`
- `max.ru`
- `web.max.ru`
- `platform-api.max.ru`
- `botapi.max.ru`

This is explicitly incomplete for a desktop client.

Likely future additions may include:

- media/upload hosts
- CDN hosts
- update hosts
- websocket endpoints
- STUN/TURN endpoints if calls are needed

## What needs to happen on the Windows host after restart

1. Detect which hypervisor is available:
   - Hyper-V
   - VirtualBox
   - VMware Workstation

2. Generate SSH keys on the host for VM administration.

3. Create a Debian VM:
   - 2 vCPU minimum
   - 4 GB RAM recommended
   - 24+ GB disk
   - NAT networking
   - no shared folders or guest integrations

4. Install Debian 12 in the guest.

5. Copy this repo or the `vm/` directory into the guest.

6. Run guest provisioning:
   - `sudo ./vm/provision.sh`

7. Edit:
   - `/etc/max-box/max-box.env`

8. Enable and start:
   - `sudo systemctl enable --now max-box.service`

9. Install `xpra` client on Windows and connect to the VM in seamless mode.

10. Verify:
   - MAX launches
   - clipboard sync is off
   - file transfer is off
   - only allowlisted destinations are reachable

11. If needed, iterate the network allowlist by observing blocked connection attempts from within the guest.

## What to do first in the new Windows-host session

1. Inspect the host to determine available hypervisor tooling.
2. Choose the implementation path with the least friction on that host.
3. Create SSH keys and a VM-specific working directory.
4. Build or create the VM.
5. Wire host-to-guest access for `ssh` and `xpra`.

## Notes for continuation

- If the Windows environment has Hyper-V, prefer Hyper-V first.
- If Hyper-V is unavailable but VirtualBox is installed, use VirtualBox.
- Keep the answer pragmatic: usability matters because the user will use MAX often.
- Prefer `xpra` seamless mode over browser/HTML5 mode.
- Do not weaken isolation just to make the first run easier unless the user approves it.
