/// The only place that names public infrastructure this app uses.
///
/// Scum With Friends is fully peer-to-peer: it runs no server of its own.
/// The first SDP/ICE exchange rides public Nostr relays (configured below);
/// direct connectivity is discovered through public STUN servers only.
/// There is deliberately no TURN entry: when two peers cannot connect
/// directly the app says so and the host continues with a cat in that seat.
library network_config;

/// Well-known public Nostr relays (NIP-01). The client publishes to all of
/// them and reads from all of them; any single relay only ever sees
/// NIP-44 ciphertext for the direct-message kinds.
///
/// Override per build with `--dart-define=SCUM_NOSTR_RELAYS=url1,url2`.
const List<String> defaultNostrRelays = [
  'wss://relay.damus.io',
  'wss://nos.lol',
  'wss://relay.nostr.band',
  'wss://relay.primal.net',
];

List<String> get nostrRelays {
  const override = String.fromEnvironment('SCUM_NOSTR_RELAYS');
  if (override.isEmpty) return defaultNostrRelays;
  return override
      .split(',')
      .map((value) => value.trim())
      .where((value) => value.isNotEmpty)
      .toList();
}

/// Public STUN servers, in one place. STUN gives peers their public
/// candidates; nothing here relays media.
const List<String> defaultStunUrls = [
  'stun:stun.l.google.com:19302',
  'stun:stun1.l.google.com:19302',
  'stun:stun.cloudflare.com:3478',
];
