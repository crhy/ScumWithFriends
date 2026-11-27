import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:scum_with_friends/online/discover.dart';
import 'package:scum_with_friends/online/friends.dart';
import 'package:scum_with_friends/online/identity.dart';
import 'package:scum_with_friends/online/signaling_client.dart';

/// A tiny in-process NIP-01 relay (same shape as in the sw04 signaling
/// tests): stores events and answers REQ subscriptions by kinds/#p/#t.
class FakeRelay {
  late final HttpServer _server;
  final List<Map<String, dynamic>> storedEvents = [];
  final List<WebSocket> _sockets = [];
  final List<({WebSocket socket, String subId, Map<String, dynamic> filter})>
      _subs = [];

  String get url => 'ws://127.0.0.1:${_server.port}/fake-relay';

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
        for (final filter
            in message.skip(2).map((f) => Map<String, dynamic>.from(f as Map))) {
          _subs.add((socket: sender, subId: subId, filter: filter));
          for (final event in storedEvents) {
            if (_matches(event, filter)) {
              _send(sender, jsonEncode(['EVENT', subId, event]));
            }
          }
          _send(sender, jsonEncode(['EOSE', subId]));
        }
      case 'EVENT':
        final event = Map<String, dynamic>.from(message[1] as Map);
        storedEvents.add(event);
        final delivery = <({WebSocket socket, String subId})>[
          for (final sub in _subs)
            if (sub.socket != sender && _matches(event, sub.filter))
              (socket: sub.socket, subId: sub.subId),
        ];
        for (final target in delivery) {
          _send(target.socket, jsonEncode(['EVENT', target.subId, event]));
        }
        _send(sender, jsonEncode(['OK', event['id'], true, '']));
      default:
        break;
    }
  }

  void _send(WebSocket socket, String message) {
    // A client that closed its socket between its last publish and our
    // reply must not fail the test: the frame was simply too late.
    try {
      socket.add(message);
    } catch (_) {}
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

/// matchmaking durations small enough for a test, realistic defaults
/// otherwise (see DiscoverSession docs).
class Fast {
  static const heartbeat = Duration(milliseconds: 150);
  static const freshness = Duration(milliseconds: 400);
  static const window = Duration(milliseconds: 900);
  static const soloWait = Duration(milliseconds: 1600);
  static const tick = Duration(milliseconds: 200);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late FakeRelay relay;
  final clients = <SignalingClient>[];
  final sessions = <DiscoverSession>[];

  Future<SignalingClient> clientWithKey(String key) async {
    SharedPreferences.setMockInitialValues({'identityPrivateKeyV1': key});
    final identity = await ScumIdentity.loadOrCreate();
    final client = SignalingClient(identity: identity, relays: [relay.url]);
    clients.add(client);
    return client;
  }

  Future<DiscoverSession> seeker(
    String key,
    String name, {
    Duration window = Fast.window,
    Duration soloWait = Fast.soloWait,
    Duration freshness = Fast.freshness,
  }) async {
    final session = DiscoverSession(
      signaling: await clientWithKey(key),
      displayName: name,
      heartbeat: Fast.heartbeat,
      freshness: freshness,
      window: window,
      soloWait: soloWait,
      tick: Fast.tick,
    );
    sessions.add(session);
    return session;
  }

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    relay = FakeRelay();
    await relay.start();
  });

  tearDown(() async {
    for (final session in sessions) {
      await session.cancel();
      await session.close();
    }
    sessions.clear();
    clients.clear();
    // relay.stop() closes the sockets; closing clients here races the
    // relay's OK replies and fails the test with "StreamSink is closed".
    await relay.stop();
  });

  group('discover: start a game with 1-3 random strangers', () {
    test('2 seekers end in exactly one table with exactly one host', () async {
      final seekers = [
        await seeker('a' * 64, 'One'),
        await seeker('b' * 64, 'Two'),
      ];
      for (final session in seekers) {
        await session.start();
      }
      final results = await Future.wait(
        seekers.map((s) => s.outcome.timeout(const Duration(seconds: 8))),
      );

      final hosts = results.where((r) => r.isHost).toList();
      expect(hosts, hasLength(1), reason: 'exactly one host');
      expect(results.where((r) => !r.isHost), hasLength(1));
      final roomCode = hosts.first.room.roomCode;
      expect(
        results.every((r) => r.room.roomCode == roomCode),
        isTrue,
        reason: 'exactly one table',
      );
      expect(hosts.first.strangers, hasLength(1));
      expect(hosts.first.solo, isFalse);
    });

    test('3 seekers end in exactly one table with exactly one host', () async {
      final seekers = [
        await seeker('a' * 64, 'One'),
        await seeker('c' * 64, 'Two'),
        await seeker('e' * 64, 'Three'),
      ];
      for (final session in seekers) {
        await session.start();
      }
      final results = await Future.wait(
        seekers.map((s) => s.outcome.timeout(const Duration(seconds: 8))),
      );

      final hosts = results.where((r) => r.isHost).toList();
      expect(hosts, hasLength(1));
      final host = hosts.single;
      expect(host.strangers, hasLength(2));
      final joiners = results.where((r) => !r.isHost).toList();
      expect(joiners, hasLength(2));
      for (final joiner in joiners) {
        expect(joiner.room.hostId, host.room.selfId);
        expect(joiner.room.roomCode, host.room.roomCode);
      }
    });

    test('4 seekers end in exactly one table with exactly one host', () async {
      final seekers = [
        await seeker('a' * 64, 'One'),
        await seeker('b' * 64, 'Two'),
        await seeker('c' * 64, 'Three'),
        await seeker('d' * 64, 'Four'),
      ];
      for (final session in seekers) {
        await session.start();
      }
      final results = await Future.wait(
        seekers.map((s) => s.outcome.timeout(const Duration(seconds: 8))),
      );

      final hosts = results.where((r) => r.isHost).toList();
      expect(hosts, hasLength(1));
      expect(hosts.single.strangers, hasLength(3));
      expect(results.where((r) => !r.isHost), hasLength(3));
      final roomCode = hosts.single.room.roomCode;
      expect(results.every((r) => r.room.roomCode == roomCode), isTrue);
    });

    test('a seeker that vanishes mid-matchmaking is dropped', () async {
      final vanishing = await seeker(
        'd' * 64,
        'Ghost',
        freshness: const Duration(milliseconds: 300),
        window: const Duration(milliseconds: 1000),
        soloWait: const Duration(seconds: 3),
      );
      final survivors = [
        await seeker(
          'a' * 64,
          'One',
          freshness: const Duration(milliseconds: 300),
          window: const Duration(milliseconds: 1000),
          soloWait: const Duration(seconds: 3),
        ),
        await seeker(
          'b' * 64,
          'Two',
          freshness: const Duration(milliseconds: 300),
          window: const Duration(milliseconds: 1000),
          soloWait: const Duration(seconds: 3),
        ),
        await seeker(
          'c' * 64,
          'Three',
          freshness: const Duration(milliseconds: 300),
          window: const Duration(milliseconds: 1000),
          soloWait: const Duration(seconds: 3),
        ),
      ];

      await vanishing.start();
      for (final session in survivors) {
        await session.start();
      }
      // The ghost stops seeking immediately: its heartbeat expires long
      // before any host commits to a table. Listen before cancelling:
      // its outcome must resolve as cancelled, never as a finished table.
      final ghostLeft = vanishing.outcome.then<void>(
        (_) => throw StateError('the ghost finished matchmaking'),
        onError: (Object error) {
          expect(error, isA<DiscoverCancelledException>());
        },
      );
      await Future<void>.delayed(const Duration(milliseconds: 50));
      await vanishing.cancel();
      await ghostLeft;

      final results = await Future.wait(
        survivors.map((s) => s.outcome.timeout(const Duration(seconds: 8))),
      );

      final hosts = results.where((r) => r.isHost).toList();
      expect(hosts, hasLength(1), reason: 'the survivors still make one table');
      expect(results.where((r) => !r.isHost), hasLength(2));
      expect(
        hosts.single.strangers,
        isNot(contains(vanishing.signaling.selfPubkey)),
        reason: 'the vanished seeker is never invited to the table',
      );
      for (final joiner in results.where((r) => !r.isHost)) {
        expect(joiner.room.roomCode, hosts.single.room.roomCode);
      }
    });

    test('a lone seeker starts with cats after the timeout', () async {
      final lone = await seeker('a' * 64, 'Lone');
      await lone.start();
      final outcome =
          await lone.outcome.timeout(const Duration(seconds: 8));
      expect(outcome.solo, isTrue);
      expect(outcome.isHost, isTrue, reason: 'its own table, cats in seats');
      expect(outcome.strangers, isEmpty);
    });

    test('seekers on another protocol version are ignored', () async {
      // A raw client seeks on a version we do not speak.
      SharedPreferences.setMockInitialValues({
        'identityPrivateKeyV1': 'z' * 64,
      });
      final alienIdentity = await ScumIdentity.loadOrCreate();
      final alien =
          SignalingClient(identity: alienIdentity, relays: [relay.url]);
      clients.add(alien);
      await alien.connect();
      alien.subscribeDiscover();
      alien.publishDiscoverSeek({'v': 999, 'name': 'Alien', 'seats': 4});

      final seekerOne = await seeker('a' * 64, 'One');
      final seekerTwo = await seeker('b' * 64, 'Two');
      await seekerOne.start();
      await seekerTwo.start();
      final results = await Future.wait([
        seekerOne.outcome.timeout(const Duration(seconds: 8)),
        seekerTwo.outcome.timeout(const Duration(seconds: 8)),
      ]);
      for (final result in results) {
        expect(
          result.strangers,
          isNot(contains(alien.selfPubkey)),
          reason: 'a wrong-version seeker is never invited',
        );
      }
      expect(
        results.any((r) => r.isHost),
        isTrue,
        reason: 'the compatible seekers still match each other',
      );
    });

    test('strangers are not auto-friended', () async {
      final seekers = [
        await seeker('a' * 64, 'One'),
        await seeker('b' * 64, 'Two'),
      ];
      for (final session in seekers) {
        await session.start();
      }
      await Future.wait(
        seekers.map((s) => s.outcome.timeout(const Duration(seconds: 8))),
      );

      // Discover hands the stranger pubkeys to the lobby to ask about,
      // but the friends store stays empty until the player taps "Add".
      final store = await FriendsStore.open();
      expect(store.friends, isEmpty);
    });
  });
}
