# Roadmap

## v0.1 - playable vertical slice

- [x] Standalone Flutter identity.
- [x] Preserve local Scum-with-cats mode.
- [x] Host/join private rooms.
- [x] 1-4 humans; cats fill open seats.
- [x] WebRTC audio mesh.
- [x] Reliable WebRTC game channels.
- [x] Host-authoritative Scum engine.
- [x] Per-seat filtered game state.
- [x] Cat takeover when a guest leaves.
- [x] ~~Ephemeral signaling service~~ replaced by fully peer-to-peer Nostr relay signaling (sw04); the old `server/` is deprecated.
- [x] ~~coturn REST credentials~~ replaced by public STUN only; no TURN by design.
- [x] One identity keypair per install; a peer IS its pubkey.
- [x] Friends list saved after each match; encrypted invite / Join-Decline; rename/remove.
- [x] Discover: start a game with 1-3 random strangers (sw05) - signed
  kind 20002 seeks on a fixed Nostr tag, deterministic lowest-pubkey
  hosting, cats for empty seats, camera off at start, strangers never
  auto-added as friends.
- [x] Plain-words "their network blocks peer-to-peer" message with a cat in that seat.
- [x] Basic online table/action UI.
- [x] Run Flutter analyzer/tests on development machine.
- [x] Real card faces, and every play shown on its own on every device.
- [x] Cat levels, including Ruthless, in online games.
- [ ] Android two-device LAN test.
- [ ] Android two-network direct-P2P test (Wi-Fi vs cellular), including the no-direct-connection cat-in-seat path.
- [ ] Friends invites delivered while the app is closed: wake/inbox design.
- [ ] Linux <-> Android cross-platform test.
- [ ] Polish online UI to match original physical card table.
- [ ] App icon/store art and privacy policy.

## v0.2 - resilient friends release

- [x] Reconnect to the same seat for a grace period (45s `seatGrace`, f249).
- Host migration if the original host drops. (Snapshot handoff and
  successor adoption shipped: the host feeds its canonical state to the
  one elected successor guest - lowest hex peerId among the humans, f261
  - and when the host drops that successor adopts the snapshot and
  finishes the match on its own device, f264; survivors' re-host
  pending.)
- Share-sheet deep links for room invites.
- App-layer FrameCryptor voice E2EE and verification phrase.
- Voice activity indicators.
- Bluetooth/speaker output selector where platform APIs permit.
- [x] Push-to-talk option (with it on the mic is muted by default and live only while the Talk button is held; persisted with the call defaults).
- Background/lock-screen audio behavior on mobile.
- [x] Network quality indicator (each peer's link is worded good/fair/poor from its live stats, with hysteresis so a flaky link never reads good; f258).
- [x] Protocol versioning and sequence numbers (protocolVersion = 1; every host message carries it and a game_command without it is ignored; a per-seat seq drops replayed/out-of-order commands).

## v0.3 - release engineering

- Android closed testing / Play release.
- Linux Flatpak packaging.
- Windows package.
- macOS signing/notarization.
- iOS TestFlight/App Store.
- Automated release artifacts in GitHub Actions.
- Crash reporting designed to exclude room/game/audio content.

Desktop bundle artifacts now ship from CI (f267): the `linux` job builds and uploads the Linux debug bundle (also gate-verified on Linux dev machines), and the `macos` job builds and uploads the unsigned macOS `--debug` app on GitHub's macOS runners only. Linux Flatpak packaging now ships from CI too (f276): the release `flatpak` job stages the Linux debug bundle as the manifest's `prebuilt` dir, validates the metainfo with `appstreamcli validate --strict`, and builds and uploads an installable `ScumWithFriends.flatpak` against the 25.08 freedesktop runtime (the real bundle build only proves on a GitHub runner, the only place with the Flathub runtime); the Windows package and macOS signing/notarization items below stay pending.

## Later, only if wanted

- ~~Friends~~ shipped locally in sw04 (pubkey-based, never an account).
- Persistent stats synced across devices.
- Spectators.
- ~~Public matchmaking~~ shipped in sw05 as Discover (no server of ours).
- Ranked server-authoritative mode.
- Text chat/reactions.

Public matchmaking changes the moderation and anti-cheat requirements substantially. rhY asked for it anyway (2026-11-27); sw05's Discover keeps it light: seeks are ephemeral and signed, strangers are never auto-friended, and the camera starts off in Discover games.
