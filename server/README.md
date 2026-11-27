# DEPRECATED - this server is not used by the app anymore

Since task **sw04** Scum With Friends is fully peer-to-peer: the app
signaling now runs over public Nostr relays (see
`lib/online/signaling_client.dart` and `lib/online/network_config.dart`),
NAT traversal uses public STUN only, and there is no TURN. **No app code
references anything in this directory.**

It is kept here on purpose:

- as a fallback for networks where Nostr relays are blocked (an operator
  can still run it and pair with the pre-sw04 protocol), and
- because its tests (`test/`) keep the old protocol documented by example.

Do not deploy it for normal play. `bin/server.dart`, `Dockerfile`,
`docker-compose.yml` and `coturn/` are the retired Dart signaling service
and coturn configuration; nothing in `lib/` talks to `wss://…/ws` or
`SCUM_SIGNAL_URL` any more.
