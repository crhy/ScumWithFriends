# Protocol

Protocol version: **0.2**

There are two separate channels: the Nostr relay-backed signaling path and
the WebRTC game data channel. Identity is a per-install secp256k1 keypair
(Nostr/NIP-01); a peer IS its 64-char hex pubkey. There is no server of
ours: events are published to every configured public relay and read from
all of them.

## Signaling (Nostr relays)

Standard NIP-01 relay messages (`REQ`/`EVENT`/`EOSE`). A client keeps a
permanent inbox subscription `{"kinds":[20001], "#p":[<own pubkey>]}`.

### Kinds

- **kind 20000 - join hello (plaintext).** Tagged `["t", "<room code>"]`.
  Content: `{"pubkey":"<joiner>","name":"Jill"}`. Only public identity data;
  the host subscribes to `{"kinds":[20000], "#t":[<code>]}`.
- **kind 20002 - discover seek (plaintext, ephemeral).** Tagged
  `["t", "swf-discover-v1"]`. Content:
  `{"v":2,"name":"Ana","seats":4}`, signed and re-signed (heartbeat) by the
  seeker's own identity key. See `Discover` below.
- **kind 20001 - addressed message (encrypted).** Tagged
  `["p", "<recipient pubkey>"]`. Content is a NIP-44 v2 payload, so relays
  see ciphertext only. Inner JSON always carries a `"type"`:

| type | direction | payload |
| --- | --- | --- |
| `welcome` | host -> joiner | `roomCode`, `hostPubkey`, `hostName`, `peers[]`, `locked` |
| `join_error` | host -> joiner | `message` (room locked) |
| `peer_joined` | host -> members | `peer{pubkey,name}` |
| `peer_left` | guest -> host; host -> members | `pubkey` |
| `room_locked` | host -> members | `locked` |
| `room_closed` | host -> members | - |
| `signal` | any -> any peer | `signal{...}` (SDP/ICE below) |
| `room_invite` | host -> friend | `roomCode`, `name` |
| `invite_response` | friend -> host | `accepted` |

### WebRTC signaling

After decrypting a `signal` message it is used exactly like:

```json
{
  "type":"signal",
  "from":"<peer pubkey>",
  "signal":{"kind":"sdp","type":"offer","sdp":"..."}
}
```

ICE candidates use `kind: "ice"` with `candidate`, `sdpMid`, and
`sdpMLineIndex`. SDP/ICE events older than five minutes are dropped, so
replayed relay events cannot pollute a live match. Received events must pass
id-hash and BIP-340 signature checks before use.

ICE configuration is STUN-only from `lib/online/network_config.dart`:
public STUN servers, no TURN, no credentials. If direct peer-to-peer fails
the app tells the players and seats a cat.

SDP offers and answers negotiate two transceivers per peer: microphone audio
and a small seat camera video (320x240, up to 15 fps, sender capped at
~300 kbps). A peer with no camera, or with camera permission denied, offers
audio only and the call continues voice-only.

### Lock

The host sends `{"type":"room_locked","locked":true}` encrypted to every
member and rejects further join hellos.

### Discover (sw05)

"Discover" starts a game with 1-3 random strangers without any coordinator
and no server of ours (see `lib/online/discover.dart`):

- Every seeker publishes a signed, ephemeral kind 20002 seek on the fixed
  tag `swf-discover-v1` to every configured relay, refreshing it by
  heartbeat. Seekers not seen in the last ~30 seconds are treated as gone;
  a seeker whose `v` differs from our protocol version is ignored
  completely.
- Matching is deterministic: among seekers seen in the last ~30 seconds the
  lowest pubkey hosts (kind 20000 room as usual) and invites the next 1-3
  seekers, oldest seek first, as encrypted `room_invite` messages.
  Everyone else waits for that invite and joins; a lone seeker starts with
  cats after a short wait.
- Strangers are never added to Friends automatically: the table exit asks
  "Add <name> as a friend?" per player.
- In Discover games the camera starts off (mic on); each player turns their
  camera on themselves.

### Invites

"Invite" on the friends screen publishes a `room_invite` to that friend's
pubkey. The friend's app shows Join/Decline when it next reads its inbox;
Decline answers `{"type":"invite_response","accepted":false}`.

## Game data channel

Data channel label: `game`

Host opens one reliable ordered channel to each guest.

### Commands: guest -> host

Play:

```json
{"type":"game_command","command":"play","cards":"7S 7H"}
```

Pass:

```json
{"type":"game_command","command":"pass"}
```

Trade selection:

```json
{"type":"game_command","command":"trade","cards":"3C 4D"}
```

Advance/score round (host seat only):

```json
{"type":"game_command","command":"next_round"}
```

The host never trusts the client's `cards` value. It reconstructs cards and calls the canonical rules methods, which reject illegal state transitions.

### State: host -> guest

```json
{
  "type":"game_state",
  "view": {
    "localSeat": 1,
    "seats": [...],
    "scores": [3,2,1,0],
    "roundsCompleted": 1,
    "totalRounds": 8,
    "firstRound": false,
    "roundStatus": "playing",
    "roundOver": false,
    "matchOver": false,
    "currentPlayer": 1,
    "handCounts": [9,8,10,11],
    "finishPositions": [null,null,null,null],
    "hand": "AS KH ...",
    "receivedCards": "...",
    "role": "Vice President",
    "roleNames": ["President","Vice President","Vice Scum","Scum"],
    "tradeCardsRequired": 0,
    "legalPlays": ["7S", "7S 7H"],
    "canPass": true,
    "trickActions": [...],
    "lastTrickActions": [...],
    "hostSeat": 0,
    "winningSeats": []
  }
}
```

`lastTrickActions` is the trick that just ended, shown until the next lead; `hostSeat` is the seat that deals the next
round (not 0 after a host takeover). Both are optional: a guest treats them as empty and 0 when an older host omits them.
The host sends one state per play and waits 0.9 s before each cat's turn, 1.8 s after a won trick.

Important: a guest never receives the canonical `ScumMatch` JSON - except
the single ELECTED successor below, and only for host-migration warmth.

### Host snapshot: host -> elected successor

```json
{
  "type":"host_snapshot",
  "protocolVersion":1,
  "seq":3,
  "from":"<host pubkey>",
  "match":{...canonical ScumMatch JSON: rules, scores, previousRounds, currentRound...}
}
```

The successor is the lowest hex peerId among the human guests - the same
deterministic lowest-pubkey election as Discover uses, so every device names
the same successor without coordination. Cats and the host are never elected;
a host with no human guest sends no snapshots. Exactly ONE successor receives
them, after every state distribution, with strictly increasing seqs. The
guest validates each one (type, `protocolVersion` 1, `from` = the host, seq
strictly greater - the command replay rule verbatim) and stores the latest
validated copy for the host-migration task; a snapshot is never applied to
the guest's game view and never forwarded on. Randomness is used only for
future deals, so no rng state travels: a successor continues dealing with its
own rng. The takeover itself is the host-migration task.

### Call state: peer -> peer

Alongside the game commands, every peer announces its own microphone and
camera state on the same `game` data channel whenever it changes (mute,
camera off, leave call, device change):

```json
{"type":"call_state","peerId":"...","micOn":true,"cameraOn":false}
```

`PeerMesh` consumes these itself and surfaces them as `peer_call_state`
events; they never reach the game layer. Voice activity is measured locally
from inbound audio stats (`peer_speaking` events), not sent over the wire.
Muting or hiding an opponent "for me", and the opponent volume slider, are
local-only and never transmitted.

## 0.2 transport note

The 0.1 signaling protocol (a WebSocket rendezvous server at `/ws`, see
`server/`) is retired; `server/README.md` marks it deprecated. The game data
channel below is unchanged between 0.1 and 0.2.

## Next protocol revisions

- `protocolVersion` field and compatibility rejection (Discover seeks
  carry `v` and reject mismatches since sw05; room join/messages next).
- monotonic command/state sequence numbers.
- reconnect grace period shipped in 0.2: an install IS its pubkey, so a
  reconnect is the same `peerId` and needs no token. Commands the away peer
  sent while its channel was down are simply not replayed; the host sends a
  fresh view the moment the seat is reclaimed.
- host migration snapshot handoff: shipped in 0.2 (f261) - the host keeps
  one elected successor warm with validated canonical `host_snapshot`
  messages. Successor adoption shipped in 0.2 (f264): when the host drops,
  the guest holding the latest validated snapshot - the elected successor
  among the humans that remain - adopts the match on its own device: seats
  keep their seat indices (scores and round positions never move), the
  departed host and unreachable humans become cats through the existing
  machinery, and the adopted snapshot seqs resume strictly increasing from
  the adopted seq. The surviving humans' re-host over signaling stays
  pending.
- app-layer media E2EE key messages.
