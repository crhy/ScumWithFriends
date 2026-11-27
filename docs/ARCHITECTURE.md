# Architecture

## 1. Product boundary

Scum With Friends is a Scum-only product. The original Cards With Cats codebase is used as an implementation source, but the new app has its own package name, platform application IDs, releases, server, privacy policy, and store listing.

The first bootstrap intentionally retains unused upstream game source files so the fork can become green before destructive cleanup. Flutter tree shaking keeps unused games out of release code. After Android/Linux online play is verified, Hearts/Spades/Oh Hell/Bridge source can be removed in a cleanup commit.

## 2. Why host-authoritative

The existing `ScumMatch`/`ScumRound` model is already deterministic, serializable, tested rules code. Instead of duplicating it in a cloud service, one player's device (the room host) owns the canonical match.

Benefits:

- Reuses the exact rules and AI already in Cards With Cats.
- No cloud database is needed for v0.1.
- The service never needs to receive card hands.
- Hosting costs are dominated by TURN bandwidth only when direct P2P fails.
- Offline one-human/three-cat mode remains almost unchanged.

Trade-off: the host is trusted for game integrity and technically has access to all hands. This is fine for private games among friends. A future competitive mode could move authority to a server without changing the client command/view protocol.

## 3. Components

### Flutter client

- `lib/scum/scum.dart`: canonical rules model from Cards With Cats.
- `lib/scum/scum_ai.dart`: cat decision-making.
- `lib/scum_ui.dart`: original local table UI.
- `lib/online/signaling_client.dart`: room and signaling WebSocket client.
- `lib/online/peer_mesh.dart`: WebRTC audio+video mesh plus host-to-guest data channels. Camera streams are small (320x240, <=15 fps, ~300 kbps), and a missing/denied camera degrades that device to voice-only without crashing.
- `lib/online/online_call.dart`: the voice+video call surface the table UI drives (`OnlineCall`); `PeerMesh` implements it, tests use a fake mesh.
- `lib/online/scum_network.dart`: command validation, cat advancement, and privacy-filtered views.
- `lib/online/online_lobby.dart`: host/join flow and first online game UI.

### Signaling service

A small Dart/Shelf process keeps only in-memory room membership. It accepts:

- create room
- join room
- relay SDP/ICE signaling
- lock room after match starts
- issue temporary coturn REST credentials

It does not receive game commands, game state, or media.

### TURN

coturn handles difficult NAT/firewall cases. It relays encrypted WebRTC packets; it is not the voice mixer. The same server can be used by all four peers.

## 4. Online lifecycle

1. Host connects to `wss://.../ws` and creates an ephemeral room.
2. Server returns an 8-character room code, peer ID, ICE server list, and temporary TURN credentials.
3. Friends join using the code.
4. Every existing peer creates a WebRTC offer to the newcomer. This deterministic direction avoids offer glare.
5. Every human pair obtains an audio connection, and a small seat video connection when both devices have a usable camera.
6. The host additionally opens a reliable ordered `game` data channel to every guest.
7. Host presses Start. Signaling room is locked to prevent mid-match joins.
8. Host assigns humans to seats in join order and fills remaining seats with cats.
9. Host creates one `ScumMatch` and sends each human a filtered `OnlineScumView`.
10. Guests send commands (`play`, `pass`, `trade`) only to the host over the data channel.
11. Host validates the command with `ScumRound`, advances any cat turns, and broadcasts fresh filtered views.
12. If a guest leaves, the host converts that seat to a cat and continues.
13. If the host leaves, v0.1 ends the room. Host migration is a v0.2 goal.

## 5. Seat policy

Scum remains a four-seat game.

| Humans | Cats | Result |
| ---: | ---: | --- |
| 1 | 3 | Existing solo experience |
| 2 | 2 | Two friends + two cats |
| 3 | 1 | Three friends + one cat |
| 4 | 0 | Fully human table |

Host is seat 0. Guests occupy seats 1-3 by join order. This is an implementation seat number only; President/Scum roles continue to be reassigned by round finish order exactly as the rules engine already does.

## 6. State filtering

Never send `ScumMatch.toJson()` to a guest. It contains all hands.

Each `OnlineScumView` includes only:

- local seat and roster
- public scores and round number
- public role/finish information
- each player's card count
- public current trick actions
- local hand
- local received cards
- local trade requirement
- local legal plays and pass permission

This also makes the UI simpler: the host tells the client which complete sets are legal, while still re-validating a chosen set when it comes back.

## 7. Reliability

- Game data channel: ordered/reliable WebRTC default behavior.
- Game commands are idempotency-safe enough for the initial protocol because a data channel does not duplicate messages; sequence IDs can be added when reconnect/resume lands.
- Signaling rooms are memory-only and expire.
- No matchmaking database in v0.1.
- Guest disconnect -> cat takeover.
- Host disconnect -> session ends in v0.1.

## 8. Scale

A four-person full mesh has six pairwise peer connections total and three outgoing audio streams per device at most. That is a good fit for Opus voice. Each device additionally sends at most three camera videos, each capped near 300 kbps at 320x240/15fps, which is deliberately coarse - the seat video is presence, not a broadcast. If the product later expands beyond four people, switch media to an SFU such as LiveKit/mediasoup while keeping gameplay on the host data channels or a dedicated game server.
