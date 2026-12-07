import 'package:flutter_test/flutter_test.dart';
import 'package:scum_with_friends/online/network_config.dart';

/// network_config is the single place that names the public infrastructure the
/// app rides. This pins that contract offline: no sockets, no widgets.
void main() {
  group('defaultNostrRelays — the public Nostr relay contract', () {
    test('exactly the four named wss:// relays, in order', () {
      expect(
        defaultNostrRelays,
        const <String>[
          'wss://relay.damus.io',
          'wss://nos.lol',
          'wss://relay.nostr.band',
          'wss://relay.primal.net',
        ],
      );
    });

    test('every relay is a wss:// URL, none is a stun:/turn: URL', () {
      for (final relay in defaultNostrRelays) {
        expect(relay.startsWith('wss://'), isTrue, reason: 'relay: $relay');
        expect(relay.startsWith('stun:'), isFalse, reason: 'relay: $relay');
        expect(relay.startsWith('turn:'), isFalse, reason: 'relay: $relay');
      }
    });
  });

  group('nostrRelays — public infra reached in the running build', () {
    test('override unset returns defaultNostrRelays exactly', () {
      // SCUM_NOSTR_RELAYS is a compile-time const String.fromEnvironment; in a
      // plain test build it is unset, so nostrRelays takes the default branch
      // and must hand back the pinned list unchanged.
      expect(nostrRelays, defaultNostrRelays);
    });
  });

  group('defaultStunUrls — the public STUN contract', () {
    test('exactly the three stun: URLs', () {
      expect(
        defaultStunUrls,
        const <String>[
          'stun:stun.l.google.com:19302',
          'stun:stun1.l.google.com:19302',
          'stun:stun.cloudflare.com:3478',
        ],
      );
    });
  });

  group('deliberate no-TURN contract', () {
    test('no entry in either list is a TURN server', () {
      // The app has no media relay: when peers cannot connect directly the
      // host continues with a cat in that seat. A TURN entry here is a bug.
      expect(defaultNostrRelays.every((u) => !u.startsWith('turn:')), isTrue);
      expect(defaultStunUrls.every((u) => !u.startsWith('turn:')), isTrue);
    });
  });
}
