# User Flows

These are the flows we care about in v1.

## Must Work

- first login
- open existing chats
- send text message
- receive text message
- send image
- receive image
- send file
- receive file
- play voice messages (audio playback VM-to-host)
- copy text from MAX to Windows clipboard
- app restart preserves login session (gnome-keyring persistence)

## Nice To Have

- desktop notifications inside the guest session

## Out Of Scope For v1

- voice calls
- video calls
- microphone access
- webcam access
- paste from host clipboard into MAX

## Test Method

Each flow should be tested on its own while network events are logged.

For every event we should be able to say:

- what the user did
- which host was contacted
- which port and protocol were used
- whether the connection was required for the flow

That gives us a clean basis for the final allowlist.

See [network-traffic-report.md](network-traffic-report.md) for the completed
analysis from learn mode.
