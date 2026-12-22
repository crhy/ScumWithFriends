import 'dart:async';
import 'dart:convert';

import 'package:test/test.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import '../bin/server.dart';

class _Client {
  final WebSocketChannel socket;
  late final StreamIterator<dynamic> _messages = StreamIterator(socket.stream);

  _Client(Uri uri) : socket = WebSocketChannel.connect(uri);

  void send(Object? message) => socket.sink.add(jsonEncode(message));

  Future<Map<String, dynamic>> next() async {
    expect(
      await _messages.moveNext().timeout(const Duration(seconds: 5)),
      isTrue,
    );
    return jsonDecode(_messages.current as String) as Map<String, dynamic>;
  }
}

void main() {
  test('wrong field types get a controlled error and change nothing (#1)', () async {
    final service = RendezvousService(
      const TurnConfig(host: null, secret: null, ttlSeconds: 3600),
    );
    final uncaught = <Object>[];
    late final dynamic server;
    // Handler errors would surface in the zone that accepted the socket.
    await runZonedGuarded(
      () async => server = await startServer(service, address: '127.0.0.1', port: 0),
      (error, _) => uncaught.add(error),
    );
    addTearDown(() => server.close(force: true));
    final uri = Uri.parse('ws://127.0.0.1:${server.port}/ws');
    final host = _Client(uri), guest = _Client(uri), stranger = _Client(uri);

    for (final bad in [
      {'type': 'create', 'name': 5},
      {'type': 'join', 'roomCode': ['A']},
      {'type': null},
      {'type': 7},
      {},
    ]) {
      stranger.send(bad);
      expect((await stranger.next())['code'], 'bad_field', reason: '$bad');
    }
    expect(service.rooms, isEmpty);

    host.send({'type': 'create', 'name': null});
    final room = await host.next();
    guest.send({'type': 'join', 'roomCode': room['roomCode'], 'name': 'Ben'});
    final guestId = (await guest.next())['selfId'];
    expect((await host.next())['type'], 'peer_joined');

    for (final bad in [
      {'type': 'signal', 'to': 123, 'signal': {}},
      {'type': 'signal', 'to': {'id': guestId}, 'signal': {}},
      {'type': 'lock', 'locked': 'yes'},
      {'type': 'lock', 'locked': 1},
    ]) {
      host.send(bad);
      expect((await host.next())['code'], 'bad_field', reason: '$bad');
    }
    host.send({'type': 'signal', 'to': null, 'signal': {}});
    expect((await host.next())['code'], 'peer_not_found');
    host.send({'type': 'signal', 'to': guestId, 'signal': 'text'});
    expect((await host.next())['code'], 'bad_signal');
    expect(service.rooms.values.single.locked, isFalse);

    // Everyone can still talk, and locking still works for the host only.
    guest.send({'type': 'lock', 'locked': true});
    expect((await guest.next())['code'], 'not_host');
    host.send({'type': 'signal', 'to': guestId, 'signal': {'sdp': 'x'}});
    expect((await guest.next())['signal'], {'sdp': 'x'});
    guest.send({'type': 'ping'});
    expect((await guest.next())['type'], 'pong');
    host.send({'type': 'lock'});
    expect((await host.next())['locked'], isTrue);
    expect(uncaught, isEmpty);
  });
}
