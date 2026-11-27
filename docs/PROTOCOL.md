# Protocol

Protocol version: **0.1**

There are two separate channels: signaling WebSocket and WebRTC game data channel.

## Signaling WebSocket

Endpoint: `/ws`

### Create

Client:

```json
{"type":"create","name":"rhY"}
```

Server:

```json
{
  "type":"room_ready",
  "roomCode":"7KFM2QDX",
  "selfId":"...",
  "hostId":"...",
  "isHost":true,
  "locked":false,
  "peers":[...],
  "iceServers":[...]
}
```

### Join

```json
{"type":"join","roomCode":"7KFM2QDX","name":"Jill"}
```

### Membership

```json
{"type":"peer_joined","peer":{"id":"...","name":"Jill","isHost":false}}
{"type":"peer_left","peerId":"..."}
{"type":"room_closed","reason":"host_left"}
```

### WebRTC signaling

```json
{
  "type":"signal",
  "to":"peer-id",
  "signal":{"kind":"sdp","type":"offer","sdp":"..."}
}
```

Server forwards it as:

```json
{
  "type":"signal",
  "from":"peer-id",
  "signal":{...}
}
```

ICE candidates use `kind: "ice"` with `candidate`, `sdpMid`, and `sdpMLineIndex`.

SDP offers and answers negotiate two transceivers per peer: microphone audio
and a small seat camera video (320x240, up to 15 fps, sender capped at
~300 kbps). A peer with no camera, or with camera permission denied, offers
audio only and the call continues voice-only.

### Lock

Host sends:

```json
{"type":"lock","locked":true}
```

After lock, new joins are rejected.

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
    "winningSeats": []
  }
}
```

Important: a guest never receives the canonical `ScumMatch` JSON.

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

## Next protocol revisions

- `protocolVersion` field and compatibility rejection.
- monotonic command/state sequence numbers.
- reconnect token and grace period.
- host migration snapshot handoff.
- app-layer media E2EE key messages.
