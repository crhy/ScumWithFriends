import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:scum_with_friends/online/identity.dart';
import 'package:scum_with_friends/online/signaling_client.dart';

/// A tiny in-process NIP-01 relay: it stores events, answers REQ
/// subscriptions by kinds/#p/#t, and records EVERY raw frame it receives so
/// a test can assert the relay itself never sees plaintext SDP or ICE.
class FakeRelay {
  late final HttpServer _server;
  final List<String> receivedFrames = [];
  final List<Map<String, dynamic>> storedEvents = [];
  final List<WebSocket> _sockets = [];
  final List<({WebSocket socket, String subId, Map<String, dynamic> filter})>
      _subs = [];
  int _eventCounter = 0;

  String get url =>
      'ws://127.0.0.1:${_server.port}/fake-relay-$_eventCounter';

  Future<void> start() async {
    _server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server.listen((request) async {
      if (!WebSocketTransformer.isUpgradeRequest(request)) {
        request.response.statusCode = HttpStatus.upgradeRequired;
        await request.response.close();
        return;
      }
      final socket = await WebSocketTransformer.upgrade(request);
      _sockets.add(socket);
      socket.listen((raw) {
        final text = raw.toString();
        receivedFrames.add(text);
        _handle(socket, text);
      }, onDone: () => _sockets.remove(socket));
    });
  }

  void _handle(WebSocket sender, String text) {
    List<dynamic> message;
    try {
      message = jsonDecode(text) as List;
    } catch (_) {
      return;
    }
    switch (message.first) {
      case 'REQ':
        final subId = message[1] as String;
        for (final filter in message.skip(2).map((f) => Map<String, dynamic>.from(f as Map))) {
          _subs.add((socket: sender, subId: subId, filter: filter));
          for (final event in storedEvents) {
            if (_matches(event, filter)) {
              sender.add(jsonEncode(['EVENT', subId, event]));
            }
          }
          sender.add(jsonEncode(['EOSE', subId]));
        }
      case 'EVENT':
        final event = Map<String, dynamic>.from(message[1] as Map);
        _eventCounter++;
        storedEvents.add(event);
        final delivery = <({WebSocket socket, String subId})>[
          for (final sub in _subs)
            if (sub.socket != sender && _matches(event, sub.filter))
              (socket: sub.socket, subId: sub.subId),
        ];
        for (final target in delivery) {
          target.socket.add(jsonEncode(['EVENT', target.subId, event]));
        }
        sender.add(jsonEncode(['OK', event['id'], true, '']));
      default:
        break;
    }
  }

  bool _matches(Map<String, dynamic> event, Map<String, dynamic> filter) {
    final kinds = (filter['kinds'] as List?)?.cast<int>();
    if (kinds != null && !kinds.contains(event['kind'])) return false;
    for (final tagName in const ['#p', '#t']) {
      final wanted = (filter[tagName] as List?)?.cast<String>();
      if (wanted == null) continue;
      final tagged = [
        for (final tag in (event['tags'] as List? ?? const []))
          if ((tag as List).isNotEmpty && tag[0] == tagName.substring(1))
            tag[1].toString(),
      ];
      if (!wanted.any(tagged.contains)) return false;
    }
    return true;
  }

  Future<void> stop() async {
    for (final socket in _sockets) {
      await socket.close();
    }
    _sockets.clear();
    await _server.close(force: true);
  }
}

Future<SignalingClient> clientNamed(String name, List<String> relays) async {
  // The name only documents the test; each install's identity comes from
  // the (mocked) shared prefs value set just before this call.
  final identity = await ScumIdentity.loadOrCreate();
  return SignalingClient(identity: identity, relays: relays);
}

/// Waits for one signaling event of [type] on [client].
Future<Map<String, dynamic>> nextEvent(
  SignalingClient client,
  String type,
) =>
    client.events.firstWhere((event) => event['type'] == type).timeout(
      const Duration(seconds: 8),
    );

/// Waits for one signal delivered from [fromPubkey] to [client].
Future<Map<String, dynamic>> nextSignalFrom(
  SignalingClient client,
  String fromPubkey,
) =>
    client.events
        .where((event) =>
            event['type'] == 'signal' && event['from'] == fromPubkey)
        .timeout(const Duration(seconds: 8))
        .first
        .timeout(const Duration(seconds: 8));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('p2p signaling over a fake relay', () {
    late FakeRelay relay;

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      relay = FakeRelay();
      await relay.start();
    });

    tearDown(() async => relay.stop());

    test('two clients swap an offer/answer; the relay only sees ciphertext',
        () async {
      SharedPreferences.setMockInitialValues({'identityPrivateKeyV1': 'a' * 64});
      final host = await clientNamed('Host', [relay.url]);
      SharedPreferences.setMockInitialValues({'identityPrivateKeyV1': 'b' * 64});
      final guest = await clientNamed('Guest', [relay.url]);

      final room = await host.createRoom(displayName: 'Host');
      final joined = await guest.joinRoom(
        roomCode: room.roomCode,
        displayName: 'Guest',
      );
      expect(joined.hostId, host.selfPubkey);
      expect(joined.roomCode, room.roomCode);
      expect(joined.peers.map((p) => p.id), contains(host.selfPubkey));

      // The mesh-style offer/answer swap.
      const offerSdp = 'v=0 fake-offer-PLAINTEXT-MUST-NOT-LEAK';
      const answerSdp = 'v=0 fake-answer-PLAINTEXT-MUST-NOT-LEAK';
      const iceCandidate = 'candidate:1 1 udp 2130706431 PLAINTEXT-ICE 9 typ host';

      final hostSees = nextSignalFrom(host, guest.selfPubkey);
      guest.sendSignal(host.selfPubkey, {
        'kind': 'sdp',
        'type': 'offer',
        'sdp': offerSdp,
      });
      final arrived = await hostSees;
      expect(arrived['signal'], {'kind': 'sdp', 'type': 'offer', 'sdp': offerSdp});

      final guestSees = nextSignalFrom(guest, host.selfPubkey);
      host.sendSignal(guest.selfPubkey, {
        'kind': 'sdp',
        'type': 'answer',
        'sdp': answerSdp,
      });
      host.sendSignal(guest.selfPubkey, {
        'kind': 'ice',
        'candidate': iceCandidate,
      });
      final answerArrival = await guestSees;
      expect(answerArrival['signal']['type'], 'answer');

      // The relay stored and relayed everything - and never saw plaintext.
      final wire = relay.receivedFrames.join('\n');
      expect(wire, isNot(contains('PLAINTEXT-MUST-NOT-LEAK')));
      expect(wire, isNot(contains('PLAINTEXT-ICE')));
      expect(wire, isNot(contains('"sdp"')));
      expect(wire, isNot(contains('"candidate"')));
      // And it did carry the kind 20001 events themselves.
      expect(wire, contains('20001'));

      // Roster updates reach both sides.
      SharedPreferences.setMockInitialValues({'identityPrivateKeyV1': 'c' * 64});
      final latecomer = await clientNamed('Late', [relay.url]);
      final peerJoined = nextEvent(host, 'peer_joined');
      await latecomer.joinRoom(roomCode: room.roomCode, displayName: 'Late');
      final announced = await peerJoined;
      expect(announced['peer']['id'], latecomer.selfPubkey);
    });

    test('invite round-trip: invite, join, decline', () async {
      SharedPreferences.setMockInitialValues({'identityPrivateKeyV1': 'd' * 64});
      final host = await clientNamed('Host', [relay.url]);
      SharedPreferences.setMockInitialValues({'identityPrivateKeyV1': 'e' * 64});
      final friend = await clientNamed('Friend', [relay.url]);

      final room = await host.createRoom(displayName: 'Host');
      await friend.connect();
      final invited = nextEvent(friend, 'room_invite');
      await host.sendInvite(friend.selfPubkey);
      final invite = await invited;
      expect(invite['from'], host.selfPubkey);
      expect(invite['roomCode'], room.roomCode);

      final declined = nextEvent(host, 'invite_response');
      await friend.respondToInvite(host.selfPubkey, false);
      final decline = await declined;
      expect(decline['from'], friend.selfPubkey);
      expect(decline['accepted'], false);

      final accepted = nextEvent(host, 'invite_response');
      await friend.respondToInvite(host.selfPubkey, true);
      final yes = await accepted;
      expect(yes['accepted'], true);
    });
  });

  group('live relay', () {
    // The fleet's `live`-tagged relay test: flutter_test has no tag
    // support, so it self-skips unless SCUM_LIVE_RELAY_TEST=1 is set.
    test('live: offer/answer swap through one real public relay', () async {
      if (Platform.environment['SCUM_LIVE_RELAY_TEST'] != '1') {
        markTestSkipped(
          'set SCUM_LIVE_RELAY_TEST=1 to run the live relay test',
        );
        return;
      }
      const liveRelay = 'wss://nos.lol';
      SharedPreferences.setMockInitialValues({'identityPrivateKeyV1': 'c' * 64});
      final host = await clientNamed('Live Host', [liveRelay]);
      final room = await host.createRoom(displayName: 'Live Host');
      SharedPreferences.setMockInitialValues({'identityPrivateKeyV1': 'e' * 64});
      final guest = await clientNamed('Live Guest', [liveRelay]);
      final joined = await guest.joinRoom(
        roomCode: room.roomCode,
        displayName: 'Live Guest',
      );
      expect(joined.hostId, host.selfPubkey);

      const offerSdp = 'v=0 live-offer-PLAINTEXT-MUST-NOT-LEAK';
      final hostSees = nextSignalFrom(host, guest.selfPubkey);
      guest.sendSignal(host.selfPubkey, {
        'kind': 'sdp',
        'type': 'offer',
        'sdp': offerSdp,
      });
      final arrived = await hostSees;
      expect(arrived['signal']['sdp'], offerSdp);
      await host.close();
      await guest.close();
    }, timeout: const Timeout(Duration(minutes: 3)));
  });
}
