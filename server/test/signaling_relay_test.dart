import 'dart:async';
import 'dart:convert';

import 'package:test/test.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import '../bin/server.dart';

/// Collects the JSON messages a client receives, in order.
class _Client {
  final WebSocketChannel socket;
  final _incoming = <Map<String, dynamic>>[];
  final _waiters = <Completer<void>>[];
  late final StreamSubscription<dynamic> _subscription;

  _Client(WebSocketChannel channel) : socket = channel {
    _subscription = socket.stream.listen(
      (raw) {
        _incoming.add(jsonDecode(raw as String) as Map<String, dynamic>);
        if (_waiters.isNotEmpty) _waiters.removeAt(0).complete();
      },
      onError: (_) {},
    );
  }

  void send(Map<String, dynamic> message) {
    socket.sink.add(jsonEncode(message));
  }

  Future<Map<String, dynamic>> next([
    Duration timeout = const Duration(seconds: 5),
  ]) async {
    if (_incoming.isEmpty) {
      final completer = Completer<void>();
      _waiters.add(completer);
      await completer.future.timeout(timeout);
    }
    return _incoming.removeAt(0);
  }

  Future<void> close() async {
    await _subscription.cancel();
    await socket.sink.close();
  }
}

void main() {
  test('two WebSocket clients create and join a room and the server relays '
      'a signaling message between them', () async {
    final service = RendezvousService(
      const TurnConfig(host: null, secret: null, ttlSeconds: 3600),
    );
    final server = await startServer(service, address: '127.0.0.1', port: 0);
    final uri = Uri.parse('ws://127.0.0.1:${server.port}/ws');
    final host = _Client(WebSocketChannel.connect(uri));
    final guest = _Client(WebSocketChannel.connect(uri));

    try {
      host.send({'type': 'create', 'name': 'Ann'});
      final hostReady = await host.next();
      expect(hostReady['type'], 'room_ready');
      final roomCode = hostReady['roomCode'] as String;
      final hostId = hostReady['selfId'] as String;
      expect(roomCode, hasLength(8));
      expect(hostReady['isHost'], isTrue);
      expect(hostReady['hostId'], hostId);
      expect(hostReady['iceServers'], isNotEmpty);

      guest.send({'type': 'join', 'roomCode': roomCode, 'name': 'Ben'});
      final guestReady = await guest.next();
      expect(guestReady['type'], 'room_ready');
      expect(guestReady['roomCode'], roomCode);
      expect(guestReady['isHost'], isFalse);
      expect(guestReady['hostId'], hostId);
      final guestId = guestReady['selfId'] as String;
      expect(guestId, isNot(hostId));
      expect(guestReady['peers'], hasLength(2));

      final joined = await host.next();
      expect(joined['type'], 'peer_joined');
      expect((joined['peer'] as Map)['id'], guestId);

      guest.send({
        'type': 'signal',
        'to': hostId,
        'signal': {'sdp': 'offer-from-ben'},
      });
      final relayed = await host.next();
      expect(relayed['type'], 'signal');
      expect(relayed['from'], guestId);
      expect((relayed['signal'] as Map)['sdp'], 'offer-from-ben');

      // The room is now two peers strong on the server's side.
      expect(service.rooms[roomCode]?.peers, hasLength(2));
    } finally {
      await host.close();
      await guest.close();
      await server.close(force: true);
    }
  });
}
