# Scum With Friends

**Scum With Friends** is a standalone Flutter card game for 1-4 people. Friends play together online with low-latency encrypted WebRTC voice and video chat - each friend's camera sits in their seat at the table; any empty seats are filled by the cats from Cards With Cats.

This repository is forked from [crhy/CardsWithCats](https://github.com/crhy/CardsWithCats) and keeps its proven Scum rules engine, card art, cat art, sound effects, responsive table UI, and AI while replacing the four-game launcher with a Scum-first online experience.

## Product goals

- One tap to play locally with three cats.
- Host a private room and share a short room code with friends.
- Join from Android, Linux, macOS, Windows, and eventually iOS.
- 1-4 humans; cats automatically occupy every unfilled seat.
- Real-time open-mic voice with mute controls, plus a small seat video per friend (camera on/off, mute/hide an opponent for you, volume), over encrypted WebRTC media.
- **Fully peer-to-peer: no server of ours.** Signaling rides public Nostr relays; NAT traversal uses public STUN only; there is no TURN and no account.
- A peer IS a keypair: each install has one Nostr (secp256k1) key, stored with the app's private data.
- A friends list: after every match each human opponent is saved locally (pubkey, name, last played). "Invite" sends an encrypted invite to their key; their app offers Join/Decline. Friends can be renamed or removed.
- Continue playing if a guest leaves: that seat is taken over by a cat. When two peers simply cannot connect directly (their networks refuse peer-to-peer), the app says so in plain words and the host continues with a cat in that seat.
- Keep the existing Scum rules and AI as the single rules implementation.

## Architecture at a glance

```text
        public Nostr relays (nobody runs one for us)
   +---------------------------------------------------+
   | wss://relay.damus.io · wss://nos.lol · ... 4-6    |
   | store-and-forward Nostr events; SDP/ICE/invites   |
   | are NIP-44 encrypted to the recipient's pubkey -  |
   | relays see ciphertext, never hands or media       |
   +------------------------+--------------------------+
                            |
                first SDP / ICE only
                            |
       +--------------------+--------------------+
       |                    |                    |
   +--v---+             +---v---+            +---v---+
   | Host |<== WebRTC ==>| Guest |<== WebRTC ==>| Guest |
   |seat 0|  audio/video | seat1 |  audio etc.  | seat2 |
   +--+---+  + game data +-------+              +-------+
      |      \ channels per peer (ICE via public STUN only)
      +-- authoritative ScumMatch + cat AI
          filtered per-seat views over reliable
          WebRTC data channels
```

The **host device is authoritative for gameplay**. It owns the canonical `ScumMatch`, validates every command with the existing Dart rules engine, runs cat turns, and sends each human only the state they are allowed to see. No relay ever sees a player's hand.

There is no rendezvous server of ours and no TURN. WebRTC still needs SOME channel to swap the first SDP/ICE, so the app uses public Nostr relays: each install has a secp256k1 identity (one keypair, stored with the app's private data) plus a display name. Room codes map to a Nostr tag the host listens on. Ephemeral kind 20000-29999 events NIP-44 encrypted to a peer's pubkey carry SDP/ICE, roster updates and invites. STUN comes from one config file (`lib/online/network_config.dart`).

Voice and seat video ride an audio+video WebRTC mesh. With at most four humans, each device has at most three peer connections, each carrying Opus voice and an optional small (320x240, <=15 fps, ~300 kbps) camera stream. A device with no camera, or with camera permission denied, is voice-only. WebRTC uses DTLS-SRTP for encrypted media; nothing relays media. See [docs/SECURITY.md](docs/SECURITY.md) for the exact trust model and the planned application-layer E2EE hardening.

## Repository layout

```text
lib/
  cards/                   Existing playing-card model
  scum/                    Existing Scum rules + cat AI
  scum_ui.dart             Existing local Scum table
  online/
    network_config.dart    Public Nostr relays + public STUN list (the only infra named)
    identity.dart          One keypair + display name per install
    friends.dart           Local friends store (pubkey, name, last played)
    signaling_client.dart  Peer-to-peer rendezvous over Nostr relays
    peer_mesh.dart         WebRTC audio+video/data mesh
    online_call.dart       Call controls shared by the table UI
    scum_network.dart      Host-authoritative game protocol
    online_lobby.dart      Host/join lobby, online table, friends screen
server/
  DEPRECATED - the old Dart signaling service, kept for reference only;
  no app code touches it (see server/README.md)
docs/
  ARCHITECTURE.md
  PROTOCOL.md
  SECURITY.md
  ROADMAP.md
```

## Development

Requirements:

- Current stable Flutter/Dart
- Android Studio/SDK for Android builds

Client:

```sh
flutter pub get
flutter analyze
flutter test
flutter run
```

Relay choice (optional):

```sh
flutter run --dart-define=SCUM_NOSTR_RELAYS=wss://nos.lol,wss://relay.primal.net
```

The live public-relay test (skipped by default):

```sh
SCUM_LIVE_RELAY_TEST=1 flutter test test/p2p_signaling_test.dart --plain-name "live:"
```

## Playing

- **Solo**: you against three cats. Pick their level next to the back button.
- **With friends**: 1-4 people, with cats in the empty seats. The host picks the cats' level before starting.
- Every play is shown on its own, on every device; nothing is skipped or played instantly.

| Level | How the cats play |
|---|---|
| Easy, Medium | Hard, with a random legal play now and then |
| Hard | Careful play that keeps high cards for when they matter |
| Ruthless | Counts every card and simulates the rest of the round before each play |

`dart run tool/scum_level_bench.dart` measures the levels against each other.

## Suggested next steps

- **Play a real match on three or more devices on different networks.** The tests cover the rules, pacing and host
  takeover, but not a live call.
- Seat the online players around a table, as in the solo game, instead of in a list.
- Show the cats' moods online, and add quick emoji reactions.
- Remove the deprecated `server/` once nobody needs it for reference.
- Move the shared card engine into one package: `lib/scum`, `lib/hearts`, `lib/spades`, `lib/ohhell` and the game screens
  are copies of the ones in [CardsWithCats](https://github.com/crhy/CardsWithCats) and must be changed in both.

## Privacy

The architecture has no user database, no call recording, no server-side game state, and no server of ours at all. Public relays store-and-forward events; the app's SDP/ICE and invites are NIP-44 encrypted to the recipient's key, so relays see ciphertext only. The friends list lives only on your device. Full details are in [docs/PRIVACY.md](docs/PRIVACY.md) and [docs/SECURITY.md](docs/SECURITY.md). After GitHub Pages is enabled, the store privacy-policy URL is `https://crhy.github.io/ScumWithFriends/privacy.html`.

## License and credits

Scum With Friends preserves the current upstream **GNU GPL v3** `LICENSE` and the original asset attributions from Cards With Cats. The upstream README currently describes the license as BSD 3-Clause, but the actual repository `LICENSE` file is GPLv3; this fork follows the license file. Keep `LICENSE`, source availability, and the original credits when distributing builds.
