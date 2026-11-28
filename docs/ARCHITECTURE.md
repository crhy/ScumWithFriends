# Architecture

## 1. Product boundary

Scum With Friends is a Scum-only product. The original Cards With Cats codebase is used as an implementation source, but the new app has its own package name, platform application IDs, releases, server, privacy policy, and store listing.

The first bootstrap intentionally retains unused upstream game source files so the fork can become green before destructive cleanup. Flutter tree shaking keeps unused games out of release code. After Android/Linux online play is verified, Hearts/Spades/Oh Hell/Bridge source can be removed in a cleanup commit.

## 2. Why host-authoritative

The existing `ScumMatch`/`ScumRound` model is already deterministic, serializable, tested rules code. Instead of duplicating it in a cloud service, one player's device (the room host) owns the canonical match.

Benefits:

- Reuses the exact rules and AI already in Cards With Cats.
- No cloud database is needed for v0.1.
- Nobody needs to receive card hands; relays only ever see NIP-44 ciphertext.
- No hosting at all: signaling rides public Nostr relays and ICE uses public
  STUN only. There is deliberately no TURN; a direct connection that fails
  is reported plainly and a cat takes that seat.
- Offline one-human/three-cat mode remains almost unchanged.

Trade-off: the host is trusted for game integrity and technically has access to all hands. This is fine for private games among friends. A future competitive mode could move authority to a server without changing the client command/view protocol.

## 3. Components

### Flutter client

- `lib/scum/scum.dart`: canonical rules model from Cards With Cats.
- `lib/scum/scum_ai.dart`: cat decision-making.
- `lib/scum_ui.dart`: original local table UI.
- `lib/online/network_config.dart`: the only infrastructure named in the app - a configurable list of public Nostr relays and the public STUN list. No TURN.
- `lib/online/identity.dart`: one secp256k1 keypair + display name per install, stored with the app's private data. A peer IS its pubkey.
- `lib/online/friends.dart`: local friends store - after every match each human opponent (pubkey, name, last played) is saved; rename/remove supported.
- `lib/online/signaling_client.dart`: peer-to-peer rendezvous over public Nostr relays (NIP-01 transport, NIP-44 encrypted kind 20000-29999 events addressed to the recipient's pubkey).
- `lib/online/peer_mesh.dart`: WebRTC audio+video mesh plus host-to-guest data channels. Camera streams are small (320x240, <=15 fps, ~300 kbps), and a missing/denied camera degrades that device to voice-only without crashing.
- `lib/online/online_call.dart`: the voice+video call surface the table UI drives (`OnlineCall`); `PeerMesh` implements it, tests use a fake mesh.
- `lib/online/scum_network.dart`: command validation, cat advancement, and privacy-filtered views.
- `lib/online/online_lobby.dart`: host/join flow and first online game UI;
  also takes over Discover matches (handoff of the session's signaling
  client and room) and asks "Add as a friend?" per stranger after them.
- `lib/online/discover.dart`: Discover matchmaking with 1-3 random
  strangers: signed kind 20002 seeks on a fixed tag, heartbeat freshness,
  deterministic lowest-pubkey hosting, protocol-version rejection.

### Signaling (no server of ours)

The old Dart/Shelf signaling service under `server/` is deprecated and
untouched by the app. The client now talks Nostr directly to a configurable
list of public relays (publish to all, read from all):

- kind 20000 `join` events: tagged `#t <room code>`, containing only the
  joining pubkey and display name - identity that is public on Nostr anyway.
- kind 20001 ephemeral events: tagged `#p <recipient pubkey>`, content
  NIP-44 encrypted. They carry SDP offers/answers, ICE candidates, roster
  updates (`peer_joined` / `peer_left` / `room_closed`), room lock notices,
  friend invites and invite responses. Relays see ciphertext only, never
  game state or media.

- kind 20002 `discover seek` events: tagged `#t swf-discover-v1`, public
  by design (name + pubkey), signed by the seeker; the deterministic
  lowest-pubkey rule needs no coordinator and no matchmaking database.

A room code maps to a `t` tag the host listens on; joining, welcome and the
roster flow through the host's relay-backed subscription. There is no TURN:
ICE uses the public STUN list in `network_config.dart`, and a peer pair that
cannot connect directly gets a plain-words explanation plus a cat in that
seat.

## 4. Online lifecycle

1. Host connects to the public Nostr relays with its identity keypair and
   opens a room: a random 6-character code the host listens for as a `#t`
   tag.
2. The host keeps a personal inbox subscription (kind 20001, `#p` = its own
   pubkey); ICE servers come from the local STUN config.
3. Friends join using the code (kind 20000 `#t` tag; the host answers with
   an encrypted welcome carrying the roster).
4. Every existing peer creates a WebRTC offer to the newcomer, delivered as
   NIP-44 encrypted events. This deterministic direction avoids offer glare.
5. Every human pair obtains an audio connection, and a small seat video connection when both devices have a usable camera.
6. The host additionally opens a reliable ordered `game` data channel to every guest.
7. Host presses Start. The room is locked (encrypted notice to all members;
   the host rejects new join hellos).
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
- Relays store-and-forward signaling events; the app deduplicates by event id and ignores SDP/ICE older than five minutes, so replayed events from a past match cannot pollute a live one.
- A guest that closes the app sends an encrypted goodbye; sudden relay loss (app killed) is noticed as a dead game channel, not a signaling event.
- No matchmaking database at all: Discover (sw05) matches strangers with
  deterministic pubkey election over the relays it already reads.
- Guest disconnect -> their seat is held `away` for 45s (`ScumNetworkHost.seatGrace`)
  with the hand and the seat's place in the round untouched; the same peerId
  (a peer IS its pubkey) reconnecting inside that window takes the seat back.
  When the window expires a cat takes over.
- Host disconnect -> session ends in v0.1.
- ICE failure (their network blocks peer-to-peer) -> plain-words message and a cat in that seat; never a TURN fallback.

## 8. Scale

A four-person full mesh has six pairwise peer connections total and three outgoing audio streams per device at most. That is a good fit for Opus voice. Each device additionally sends at most three camera videos, each capped near 300 kbps at 320x240/15fps, which is deliberately coarse - the seat video is presence, not a broadcast. If the product later expands beyond four people, switch media to an SFU such as LiveKit/mediasoup while keeping gameplay on the host data channels or a dedicated game server.
