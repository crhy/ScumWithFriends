import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:scum_with_friends/diagnostics/crash_report.dart';
import 'package:scum_with_friends/online/discover.dart';
import 'package:scum_with_friends/online/identity.dart';
import 'package:scum_with_friends/online/signaling_client.dart';

/// f285: a Discover seeker publishes its display name long before it ever
/// joins a room, so f279's opponent path never sees it. DiscoverSession
/// registers each seeker name it records and forgets exactly them when the
/// attempt finishes, so a crash while still gathering strangers is scrubbed.
/// Same in-process FakeRelay as discover_test.dart.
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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const seekerOne = 'Marigold Quillon';
  const seekerTwo = 'Baxter Fablethorpe';

  late FakeRelay relay;
  late CrashReporter reporter;
  final sessions = <DiscoverSession>[];
  final clients = <SignalingClient>[];

  Future<SignalingClient> clientWithKey(String key) async {
    SharedPreferences.setMockInitialValues({'identityPrivateKeyV1': key});
    final identity = await ScumIdentity.loadOrCreate();
    final client = SignalingClient(identity: identity, relays: [relay.url]);
    clients.add(client);
    return client;
  }

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    reporter = CrashReporter();
    CrashReporter.instance = reporter;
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
    CrashReporter.instance = null;
    // relay.stop() closes the sockets; closing clients here races the
    // relay's OK replies and fails the test with "StreamSink is closed".
    await relay.stop();
  });

  test(
    'a Discover-only stranger display name never reaches a crash report, '
    'and the finished attempt forgets it',
    () async {
      // Two raw seekers publish signed seeks carrying planted display
      // names; neither ever joins a room, so the lobby's opponent path
      // (f279) never registers them.
      final seekerA = await clientWithKey('b' * 64);
      final seekerB = await clientWithKey('d' * 64);
      for (final seeker in [seekerA, seekerB]) {
        await seeker.connect();
        seeker.subscribeDiscover();
      }
      seekerA.publishDiscoverSeek({
        'v': discoverProtocolVersion,
        'name': seekerOne,
        'seats': 4,
      });
      seekerB.publishDiscoverSeek({
        'v': discoverProtocolVersion,
        'name': seekerTwo,
        'seats': 4,
      });

      // Gather window and solo timeout stay past the cancel below: the
      // session must not commit to a table before we end the attempt.
      final session = DiscoverSession(
        signaling: await clientWithKey('a' * 64),
        displayName: 'Mycroft Cabbagehopper',
        heartbeat: const Duration(milliseconds: 150),
        freshness: const Duration(milliseconds: 400),
        window: const Duration(seconds: 5),
        soloWait: const Duration(seconds: 10),
        tick: const Duration(milliseconds: 200),
      );
      sessions.add(session);
      // cancel() below completes the outcome with DiscoverCancelledException:
      // always keep a listener attached so the error is handled.
      final cancelled = session.outcome.then<void>(
        (_) => throw StateError('the session resolved without finishing'),
        onError: (Object error) {
          expect(error, isA<DiscoverCancelledException>());
        },
      );
      await session.start();

      // Both seekers' names are registered with the reporter (bounded wait,
      // seeks arrive on the first round-trip).
      for (var attempt = 0; attempt < 30; attempt++) {
        if (reporter.sensitiveKeys.contains(seekerOne) &&
            reporter.sensitiveKeys.contains(seekerTwo)) {
          break;
        }
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      expect(
        reporter.sensitiveKeys,
        allOf(contains(seekerOne), contains(seekerTwo)),
        reason: 'the gather registered both seeker names',
      );

      // A crash while STILL GATHERING names both strangers: neither may
      // survive into the report, while the error itself does.
      final error = StateError(
        'the seek for $seekerOne was dropped before $seekerTwo was counted',
      );
      final report = reporter.formatReport(error, StackTrace.current);
      expect(report, contains('StateError'), reason: 'the error survives');
      expect(report, contains('[redacted]'));
      expect(report, isNot(contains(seekerOne)), reason: 'leaked $seekerOne');
      expect(report, isNot(contains(seekerTwo)), reason: 'leaked $seekerTwo');

      // The Discover attempt finishes: exactly the strangers this session
      // saw are forgotten.
      await session.cancel();
      await cancelled;
      expect(
        reporter.sensitiveKeys,
        allOf(isNot(contains(seekerOne)), isNot(contains(seekerTwo))),
        reason: 'the finished Discover attempt registered neither name',
      );

      // A later report is unaffected: registration did not outlive the
      // Discover attempt, so the names pass through again.
      final lateReport = reporter.formatReport(
        StateError('$seekerOne was still seeking when $seekerTwo left'),
        null,
      );
      expect(lateReport, contains(seekerOne));
      expect(lateReport, contains(seekerTwo));
    },
  );
}
