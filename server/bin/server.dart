import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:shelf/shelf.dart';
import 'package:shelf/shelf_io.dart' as shelf_io;
import 'package:shelf_router/shelf_router.dart';
import 'package:shelf_web_socket/shelf_web_socket.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

final _rng = Random.secure();
const _roomAlphabet = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
const _idAlphabet =
    'abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789';

String _randomString(int length, String alphabet) => String.fromCharCodes(
  List.generate(
    length,
    (_) => alphabet.codeUnitAt(_rng.nextInt(alphabet.length)),
  ),
);

String _cleanName(Object? value) {
  var name = (value?.toString() ?? '').trim().replaceAll(RegExp(r'\s+'), ' ');
  if (name.isEmpty) name = 'Friend';
  return name.length <= 24 ? name : name.substring(0, 24);
}

String _cleanRoomCode(Object? value) => (value?.toString() ?? '')
    .toUpperCase()
    .replaceAll(RegExp(r'[^A-Z0-9]'), '');

Map<String, dynamic> _map(Object? value) =>
    Map<String, dynamic>.from(value as Map);

/// The first field of [message] whose type is wrong, or null when it is usable.
///
/// Peers are untrusted: every field a handler reads is checked here, before any
/// cast or room change. A missing or null optional field keeps its default.
String? invalidField(Map<String, dynamic> message) {
  if (message['type'] is! String) return 'type';
  for (final field in const ['name', 'roomCode', 'to']) {
    final value = message[field];
    if (value != null && value is! String) return field;
  }
  final locked = message['locked'];
  return locked == null || locked is bool ? null : 'locked';
}

class Peer {
  final String id;
  final String name;
  final WebSocketChannel socket;
  String? roomCode;

  Peer({required this.id, required this.name, required this.socket});

  Map<String, dynamic> publicJson({required bool isHost}) => {
    'id': id,
    'name': name,
    'isHost': isHost,
  };

  void send(Map<String, dynamic> value) {
    socket.sink.add(jsonEncode(value));
  }
}

class Room {
  final String code;
  final String hostId;
  final DateTime createdAt = DateTime.now().toUtc();
  final Map<String, Peer> peers = {};
  bool locked = false;

  Room({required this.code, required this.hostId});

  bool get full => peers.length >= 4;
}

class TurnConfig {
  final String? host;
  final String? secret;
  final int ttlSeconds;

  const TurnConfig({
    required this.host,
    required this.secret,
    required this.ttlSeconds,
  });

  List<Map<String, dynamic>> iceServersFor(String peerId) {
    final result = <Map<String, dynamic>>[
      {
        'urls': [
          Platform.environment['STUN_URL'] ?? 'stun:stun.cloudflare.com:3478',
        ],
      },
    ];
    if (host == null || secret == null || host!.isEmpty || secret!.isEmpty) {
      return result;
    }

    final expiry =
        DateTime.now().toUtc().millisecondsSinceEpoch ~/ 1000 + ttlSeconds;
    final username = '$expiry:$peerId';
    final digest = Hmac(
      sha1,
      utf8.encode(secret!),
    ).convert(utf8.encode(username));
    final credential = base64Encode(digest.bytes);
    result.add({
      'urls': [
        'turn:$host:3478?transport=udp',
        'turn:$host:3478?transport=tcp',
        'turns:$host:5349?transport=tcp',
      ],
      'username': username,
      'credential': credential,
    });
    return result;
  }
}

class RendezvousService {
  final Map<String, Room> rooms = {};
  final TurnConfig turn;

  RendezvousService(this.turn);

  String _newRoomCode() {
    for (var i = 0; i < 100; i++) {
      final code = _randomString(8, _roomAlphabet);
      if (!rooms.containsKey(code)) return code;
    }
    throw StateError('Unable to allocate a room code.');
  }

  void connected(WebSocketChannel socket) {
    Peer? peer;

    socket.stream.listen(
      (raw) {
        if (raw is! String || raw.length > 131072) {
          _sendRawError(
            socket,
            'message_too_large',
            'Signaling messages must be text and at most 128 KiB.',
          );
          return;
        }
        Map<String, dynamic> message;
        try {
          message = _map(jsonDecode(raw.toString()));
        } catch (_) {
          _sendRawError(socket, 'bad_json', 'Message must be a JSON object.');
          return;
        }

        final badField = invalidField(message);
        if (badField != null) {
          _sendRawError(
            socket,
            'bad_field',
            'The "$badField" field has the wrong type.',
          );
          return;
        }

        final type = message['type'] as String;
        if (type == 'create') {
          if (peer != null) {
            _error(
              peer!,
              'already_joined',
              'This socket already joined a room.',
            );
            return;
          }
          final p = Peer(
            id: _randomString(16, _idAlphabet),
            name: _cleanName(message['name']),
            socket: socket,
          );
          final code = _newRoomCode();
          final room = Room(code: code, hostId: p.id)..peers[p.id] = p;
          p.roomCode = code;
          rooms[code] = room;
          peer = p;
          _roomReady(p, room);
          return;
        }

        if (type == 'join') {
          if (peer != null) {
            _error(
              peer!,
              'already_joined',
              'This socket already joined a room.',
            );
            return;
          }
          final code = _cleanRoomCode(message['roomCode']);
          final room = rooms[code];
          if (room == null) {
            _sendRawError(
              socket,
              'room_not_found',
              'That room does not exist.',
            );
            return;
          }
          if (room.locked) {
            _sendRawError(socket, 'room_locked', 'That game already started.');
            return;
          }
          if (room.full) {
            _sendRawError(
              socket,
              'room_full',
              'That room already has four people.',
            );
            return;
          }
          final p = Peer(
            id: _randomString(16, _idAlphabet),
            name: _cleanName(message['name']),
            socket: socket,
          )..roomCode = code;
          room.peers[p.id] = p;
          peer = p;
          _roomReady(p, room);
          _broadcast(room, {
            'type': 'peer_joined',
            'peer': p.publicJson(isHost: false),
          }, exceptPeerId: p.id);
          return;
        }

        final p = peer;
        if (p == null || p.roomCode == null) {
          _sendRawError(socket, 'not_joined', 'Create or join a room first.');
          return;
        }
        final room = rooms[p.roomCode!];
        if (room == null) {
          _error(p, 'room_closed', 'The room is no longer available.');
          return;
        }

        switch (type) {
          case 'signal':
            final targetId = message['to'] as String?;
            final signal = message['signal'];
            final target = targetId == null ? null : room.peers[targetId];
            if (target == null || target.id == p.id) {
              _error(p, 'peer_not_found', 'The target peer is unavailable.');
              return;
            }
            if (signal is! Map) {
              _error(p, 'bad_signal', 'RTC signal payload must be an object.');
              return;
            }
            // Deliberately do not log SDP/ICE payloads.
            target.send({'type': 'signal', 'from': p.id, 'signal': signal});
            break;
          case 'lock':
            if (p.id != room.hostId) {
              _error(p, 'not_host', 'Only the host can lock the room.');
              return;
            }
            room.locked = message['locked'] as bool? ?? true;
            _broadcast(room, {
              'type': 'room_lock_changed',
              'locked': room.locked,
            });
            break;
          case 'ping':
            p.send({'type': 'pong'});
            break;
          default:
            _error(p, 'unknown_type', 'Unknown signaling message type.');
        }
      },
      onDone: () => _disconnect(peer),
      onError: (_) => _disconnect(peer),
      cancelOnError: false,
    );
  }

  void _roomReady(Peer peer, Room room) {
    peer.send({
      'type': 'room_ready',
      'roomCode': room.code,
      'selfId': peer.id,
      'hostId': room.hostId,
      'isHost': peer.id == room.hostId,
      'locked': room.locked,
      'peers': [
        for (final p in room.peers.values)
          p.publicJson(isHost: p.id == room.hostId),
      ],
      'iceServers': turn.iceServersFor(peer.id),
    });
  }

  void _disconnect(Peer? peer) {
    if (peer == null || peer.roomCode == null) return;
    final room = rooms[peer.roomCode!];
    if (room == null) return;
    room.peers.remove(peer.id);

    if (peer.id == room.hostId) {
      rooms.remove(room.code);
      _broadcast(room, {'type': 'room_closed', 'reason': 'host_left'});
    } else {
      _broadcast(room, {'type': 'peer_left', 'peerId': peer.id});
    }
  }

  void _broadcast(
    Room room,
    Map<String, dynamic> message, {
    String? exceptPeerId,
  }) {
    for (final peer in room.peers.values) {
      if (peer.id != exceptPeerId) peer.send(message);
    }
  }

  void _error(Peer peer, String code, String message) =>
      peer.send({'type': 'error', 'code': code, 'message': message});

  void _sendRawError(WebSocketChannel socket, String code, String message) {
    socket.sink.add(
      jsonEncode({'type': 'error', 'code': code, 'message': message}),
    );
  }

  void expireOldRooms(Duration maxAge) {
    final cutoff = DateTime.now().toUtc().subtract(maxAge);
    final expired = rooms.values
        .where((room) => room.createdAt.isBefore(cutoff))
        .map((room) => room.code)
        .toList();
    for (final code in expired) {
      final room = rooms.remove(code);
      if (room != null) {
        _broadcast(room, {'type': 'room_closed', 'reason': 'expired'});
        for (final peer in room.peers.values) {
          unawaited(peer.socket.sink.close());
        }
      }
    }
  }
}

Router buildRouter(RendezvousService service) {
  final router = Router();
  router.get('/health', (Request request) {
    return Response.ok(
      jsonEncode({'ok': true, 'rooms': service.rooms.length}),
      headers: {'content-type': 'application/json'},
    );
  });
  router.get(
    '/ws',
    webSocketHandler(
      (socket, _) => service.connected(socket),
      pingInterval: const Duration(seconds: 25),
    ),
  );
  return router;
}

Future<HttpServer> startServer(
  RendezvousService service, {
  String address = '0.0.0.0',
  int port = 8080,
}) async {
  final handler = Pipeline()
      .addMiddleware(logRequests())
      .addHandler(buildRouter(service).call);
  final server = await shelf_io.serve(handler, address, port);
  server.autoCompress = true;
  return server;
}

Future<void> main() async {
  final address = Platform.environment['BIND_ADDRESS'] ?? '0.0.0.0';
  final port = int.tryParse(Platform.environment['PORT'] ?? '') ?? 8080;
  final turnHost = Platform.environment['TURN_HOST'];
  final turnSecret = Platform.environment['TURN_SHARED_SECRET'];
  final turnTtl =
      int.tryParse(Platform.environment['TURN_TTL_SECONDS'] ?? '') ?? 3600;

  final service = RendezvousService(
    TurnConfig(host: turnHost, secret: turnSecret, ttlSeconds: turnTtl),
  );

  final server = await startServer(service, address: address, port: port);

  Timer.periodic(const Duration(minutes: 15), (_) {
    service.expireOldRooms(const Duration(hours: 4));
  });

  stdout.writeln(
    'Scum With Friends signaling listening on '
    'http://${server.address.host}:${server.port}',
  );
}
