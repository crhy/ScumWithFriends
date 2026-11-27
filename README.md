# Scum With Friends

**Scum With Friends** is a standalone Flutter card game for 1-4 people. Friends can play together online with low-latency encrypted WebRTC voice and video chat - each friend's camera sits in their seat at the table; any empty seats are filled by the cats from Cards With Cats.

This repository is forked from [crhy/CardsWithCats](https://github.com/crhy/CardsWithCats) and keeps its proven Scum rules engine, card art, cat art, sound effects, responsive table UI, and AI while replacing the four-game launcher with a Scum-first online experience.

## Product goals

- One tap to play locally with three cats.
- Host a private room and share a short room code with friends.
- Join from Android, Linux, macOS, Windows, and eventually iOS.
- 1-4 humans; cats automatically occupy every unfilled seat.
- Real-time open-mic voice with mute controls, plus a small seat video per friend (camera on/off, mute/hide an opponent for you, volume), over encrypted WebRTC media.
- No account required for the initial release.
- No match state, card hands, or audio stored by the rendezvous server.
- Continue playing if a guest leaves: that seat is taken over by a cat.
- Keep the existing Scum rules and AI as the single rules implementation.

## Architecture at a glance

```text
                    wss://signal.example.com
                    +------------------------+
                    | rendezvous / signaling |
                    | ephemeral rooms only   |
                    +-----------+------------+
                                |
                    SDP / ICE / TURN creds
                                |
       +------------------------+------------------------+
       |                        |                        |
   +---v----+               +---v----+               +---v----+
   | Host   |<==== WebRTC ===>| Guest |<==== WebRTC ===>| Guest |
   | seat 0 |   audio + data  | seat1 |   audio only    | seat2 |
   +---+----+               +--------+               +--------+
       |\
       | \ WebRTC audio mesh to every human
       |  \
       |   +-------------------------------+
       |
       +-- authoritative ScumMatch + cat AI
           filtered per-seat views over reliable
           WebRTC data channels
```

The **host device is authoritative for gameplay**. It owns the canonical `ScumMatch`, validates every command with the existing Dart rules engine, runs cat turns, and sends each human only the state they are allowed to see. The signaling service never needs a player's hand.

Voice and seat video ride an audio+video WebRTC mesh. With at most four humans, each device has at most three peer connections, each carrying Opus voice and an optional small (320x240, <=15 fps, ~300 kbps) camera stream. A device with no camera, or with camera permission denied, is voice-only. WebRTC uses DTLS-SRTP for encrypted media; a TURN server relays encrypted packets when direct peer-to-peer connectivity is impossible. See [docs/SECURITY.md](docs/SECURITY.md) for the exact trust model and the planned application-layer E2EE hardening.

## Repository layout

```text
lib/
  cards/                  Existing playing-card model
  scum/                   Existing Scum rules + cat AI
  scum_ui.dart            Existing local Scum table
  online/
    signaling_client.dart WebSocket rendezvous protocol
    peer_mesh.dart        WebRTC audio+video/data mesh
    online_call.dart      Call controls shared by the table UI
    scum_network.dart     Host-authoritative game protocol
    online_lobby.dart     Host/join lobby and online table
server/
  bin/server.dart         Ephemeral Dart signaling service
  Dockerfile
  docker-compose.yml      Signaling + coturn
  coturn/turnserver.conf
  test/
docs/
  ARCHITECTURE.md
  PROTOCOL.md
  SECURITY.md
  ROADMAP.md
  DEPLOYMENT.md
```

## Development

Requirements:

- Current stable Flutter/Dart
- Android Studio/SDK for Android builds
- Docker + Docker Compose to run the rendezvous/TURN service locally

Client:

```sh
flutter pub get
flutter analyze
flutter test
flutter run
```

Signaling server:

```sh
cd server
dart pub get
dart analyze
dart run bin/server.dart
```

Local server defaults to `ws://127.0.0.1:8080/ws`. Override the client URL at build/run time:

```sh
flutter run --dart-define=SCUM_SIGNAL_URL=ws://192.168.1.10:8080/ws
```

Production uses TLS:

```sh
flutter build appbundle \
  --dart-define=SCUM_SIGNAL_URL=wss://signal.example.com/ws
```

## Server deployment

See [docs/DEPLOYMENT.md](docs/DEPLOYMENT.md). The recommended first deployment is a small public VPS running the Dart signaling container and coturn. HTTPS/WSS can sit behind Caddy, nginx, or a Cloudflare Tunnel; TURN needs direct public UDP/TCP ports.

## Privacy

The initial architecture intentionally has no user database, no call recording, and no server-side game state. Rooms are short-lived in memory. The server necessarily sees connection metadata used to introduce peers. Full details are in [docs/SECURITY.md](docs/SECURITY.md). After GitHub Pages is enabled, the store privacy-policy URL is `https://crhy.github.io/ScumWithFriends/privacy.html`.

## License and credits

Scum With Friends preserves the current upstream **GNU GPL v3** `LICENSE` and the original asset attributions from Cards With Cats. The upstream README currently describes the license as BSD 3-Clause, but the actual repository `LICENSE` file is GPLv3; this fork follows the license file. Keep `LICENSE`, source availability, and the original credits when distributing builds.
