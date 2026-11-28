import 'package:dart_nostr/dart_nostr.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:scum_with_friends/online/identity.dart';
import 'package:scum_with_friends/online/online_call.dart';
import 'package:scum_with_friends/online/network_quality.dart';
import 'package:scum_with_friends/online/peer_mesh.dart';
import 'package:scum_with_friends/online/signaling_client.dart';

/// A real PeerMesh, built without dialing a relay or capturing a device.
PeerMesh _mesh() {
  final identity = ScumIdentity(
    keys: NostrKeyPairs.generate(),
    displayName: 'Me',
  );
  final room = RoomReady(
    roomCode: 'ABC123',
    selfId: identity.pubkey,
    hostId: identity.pubkey,
    isHost: true,
    locked: false,
    peers: const [],
    iceServers: const [],
  );
  return PeerMesh(signaling: SignalingClient(identity: identity), room: room);
}

const _good = PeerLinkStats(
  roundTripMs: 40,
  lostFraction: 0.0,
  availableBitrateBps: 200000,
);
const _fair = PeerLinkStats(roundTripMs: 200, lostFraction: 0.05);
const _poor = PeerLinkStats(
  roundTripMs: 900,
  lostFraction: 0.5,
  availableBitrateBps: 1000,
);

void main() {
  group('pure threshold mapping', () {
    test('one sample is ranked by thresholds, worst signal wins', () {
      expect(NetworkQualityEvaluator.rankSample(), NetworkQuality.unknown);
      expect(
        NetworkQualityEvaluator.rankSample(
          roundTripMs: 40,
          lostFraction: 0.0,
          availableBitrateBps: 200000,
        ),
        NetworkQuality.good,
      );
      // A single bad signal drags the whole sample down, even if latency is fine.
      expect(
        NetworkQualityEvaluator.rankSample(roundTripMs: 40, availableBitrateBps: 1000),
        NetworkQuality.poor,
      );
      expect(
        NetworkQualityEvaluator.rankSample(roundTripMs: 200, lostFraction: 0.05),
        NetworkQuality.fair,
      );
      expect(
        NetworkQualityEvaluator.rankSample(roundTripMs: 600),
        NetworkQuality.poor,
      );
    });

    test('no stats -> unknown (and stays unknown)', () {
      final e = NetworkQualityEvaluator();
      expect(e.update(const PeerLinkStats()), NetworkQuality.unknown);
      expect(e.update(const PeerLinkStats()), NetworkQuality.unknown);
    });

    test('one bad sample does not flip the word', () {
      final e = NetworkQualityEvaluator();
      for (var i = 0; i < 4; i++) {
        expect(e.update(_good), NetworkQuality.good);
      }
      expect(e.update(_poor), NetworkQuality.good); // one blip stays good
    });

    test('a recovered link needs a sustained improvement', () {
      final e = NetworkQualityEvaluator();
      for (var i = 0; i < 6; i++) {
        expect(e.update(_poor), NetworkQuality.poor);
      }
      // A single improvement must not jump the word to good.
      expect(e.update(_good), isNot(NetworkQuality.good));
      // Sustained improvement eventually earns "good".
      var last = e.current;
      for (var i = 0; i < 12; i++) {
        last = e.update(_good);
      }
      expect(last, NetworkQuality.good);
    });

    test('a flapping link never settles on good', () {
      final e = NetworkQualityEvaluator();
      for (var i = 0; i < 16; i++) {
        e.update(i.isEven ? _good : _poor);
      }
      expect(e.current, isNot(NetworkQuality.good));
    });

    test('the shown word is stable under constant stats', () {
      final e = NetworkQualityEvaluator();
      var last = e.update(_fair);
      for (var i = 0; i < 8; i++) {
        expect(e.update(_fair), last);
        last = e.current;
      }
    });
  });

  group('seam drives the real PeerMesh', () {
    test('no stats -> unknown, no peer_quality event', () async {
      final mesh = _mesh();
      addTearDown(mesh.close);
      final events = <Map<String, dynamic>>[];
      final sub = mesh.events.listen(events.add);

      mesh.setLinkStatsForTest({'p1': const PeerLinkStats()});
      await mesh.pollForTest();

      expect(mesh.stateFor('p1').network, NetworkQuality.unknown);
      expect(events.where((e) => e['type'] == 'peer_quality'), isEmpty);
      await sub.cancel();
    });

    test('stats reach the seat; the event fires only on change', () async {
      final mesh = _mesh();
      addTearDown(mesh.close);
      final events = <Map<String, dynamic>>[];
      final sub = mesh.events.listen(events.add);

      mesh.setLinkStatsForTest({'p1': _good});
      expect(mesh.stateFor('p1').network, NetworkQuality.unknown);
      await mesh.pollForTest();
      expect(mesh.stateFor('p1').network, NetworkQuality.good);

      int qualityEvents() =>
          events.where((e) => e['type'] == 'peer_quality' && e['peerId'] == 'p1').length;
      expect(qualityEvents(), 1);

      // The same stats again must not re-fire the word.
      await mesh.pollForTest();
      await mesh.pollForTest();
      expect(qualityEvents(), 1);

      // A genuinely worse, sustained link changes the word and re-fires.
      mesh.setLinkStatsForTest({'p1': _poor});
      for (var i = 0; i < 6; i++) {
        await mesh.pollForTest();
      }
      expect(mesh.stateFor('p1').network, NetworkQuality.poor);
      expect(qualityEvents(), greaterThan(1));

      await sub.cancel();
    });
  });
}
