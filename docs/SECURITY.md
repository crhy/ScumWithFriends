# Security and Voice Privacy

## Security goals

1. Audio is encrypted while crossing the Internet.
2. The rendezvous server does not terminate or mix voice media.
3. TURN can relay packets without being given plaintext audio by the normal architecture.
4. Guests do not receive opponents' private hands.
5. Rooms are private-by-code, short-lived, and locked when play starts.
6. No audio recording or permanent account database is part of v0.1.

## Voice transport

Voice uses audio-only WebRTC peer connections. WebRTC uses DTLS to establish SRTP keys and SRTP to encrypt media. When a TURN relay is required, the WebRTC peer connection remains the media security endpoint; coturn forwards packets.

This is encrypted peer-to-peer media transport, but the v0.1 marketing should **not** claim resistance to a malicious/compromised signaling service as a special cryptographic guarantee. Signaling carries SDP/DTLS fingerprints and can influence how peers connect. The server does not passively receive decryption keys, but stronger protection against an actively malicious signaling layer requires application-layer media encryption and peer/key verification.

## Application-layer E2EE hardening

`flutter_webrtc` exposes FrameCryptor/KeyProvider APIs, so a second encryption layer can be added before calling the product "end-to-end encrypted" in the strongest sense.

Planned hardening:

1. Host creates a random room media key that is distinct from the public room code.
2. Invite links carry that secret in the URL fragment so it is not sent to the web/signaling server by HTTP navigation.
3. Manual-code joins use a short verification/key agreement flow rather than deriving the media key from a code visible to signaling.
4. FrameCryptor encrypts encoded audio frames with rotating group keys.
5. Rotate the media key whenever a human joins or leaves.
6. Show a human-readable verification phrase in every client.

Until this is implemented and audited, UI wording should be "encrypted voice" rather than a stronger unqualified E2EE claim.

## Game-state privacy

The host is authoritative and therefore necessarily knows all game state. Guests receive only their filtered seat view. The signaling/TURN service does not need any game state at all.

For private games among friends, the host trust model is acceptable. It is not an anti-cheat architecture for ranked public matchmaking. Competitive matchmaking would require server-authoritative shuffling/dealing and protected per-player state.

## Room codes

Room codes use an 8-character alphabet that excludes visually ambiguous characters. They are invitations, not long-term credentials. Controls:

- 4-person cap.
- Room locked as soon as host starts.
- Room destroyed when host leaves.
- Maximum room age (default four hours).
- Add IP-based create/join rate limiting at the reverse proxy in production.

## TURN credentials

Never embed a permanent TURN username/password in the app. The signaling service derives time-limited coturn REST credentials with HMAC-SHA1 from a server-only shared secret. Rotate the shared secret operationally when needed.

## Metadata

Even with encrypted voice, normal networking exposes some metadata:

- signaling server: room membership, display names, timing, IP connection metadata, SDP/ICE signaling
- STUN/TURN operator: source/destination connectivity metadata and traffic volume
- host device: canonical game state

The server must not log SDP/ICE bodies, TURN credentials, or game payloads. Production proxy access logs should be minimized and retained briefly.

## Abuse controls before public matchmaking

Private invite-only rooms have a low moderation surface. Before adding public room discovery or random matchmaking, add blocking/reporting, display-name moderation, rate limits, abuse handling, and an updated privacy policy/terms.
