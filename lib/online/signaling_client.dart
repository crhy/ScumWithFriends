import 'dart:async';
import 'dart:convert';

import 'package:web_socket_channel/web_socket_channel.dart';

const defaultSignalUrl = String.fromEnvironment(
  'SCUM_SIGNAL_URL',
  defaultValue: 'ws://127.0.0.1:8080/ws',
);

Map<String, dynamic> _map(Object? value) =>
    Map<String, dynamic>.from(value as Map);

class SignalingPeer {
  final String id;
  final String name;
  final bool isHost;

  const SignalingPeer({
    required this.id,
    required this.name,
    required this.isHost,
  });

  factory SignalingPeer.fromJson(Map<String, dynamic> json) => SignalingPeer(
    id: json['id'] as String,
    name: json['name'] as String? ?? 'Friend',
    isHost: json['isHost'] as bool? ?? false,
  );

  Map<String, dynamic> toJson() => {'id': id, 'name': name, 'isHost': isHost};
}

class IceServerConfig {
  final List<String> urls;
  final String? username;
  final String? credential;

  const IceServerConfig({required this.urls, this.username, this.credential});

  factory IceServerConfig.fromJson(Map<String, dynamic> json) {
    final rawUrls = json['urls'];
    return IceServerConfig(
      urls: rawUrls is List
          ? rawUrls.map((v) => v.toString()).toList()
          : [rawUrls.toString()],
      username: json['username'] as String?,
      credential: json['credential'] as String?,
    );
  }

  Map<String, dynamic> toWebRtcJson() => {
    'urls': urls,
    if (username != null) 'username': username,
    if (credential != null) 'credential': credential,
  };
}

class RoomReady {
  final String roomCode;
  final String selfId;
  final String hostId;
  final bool isHost;
  final bool locked;
  final List<SignalingPeer> peers;
  final List<IceServerConfig> iceServers;

  const RoomReady({
    required this.roomCode,
    required this.selfId,
    required this.hostId,
    required this.isHost,
    required this.locked,
    required this.peers,
    required this.iceServers,
  });

  factory RoomReady.fromJson(Map<String, dynamic> json) => RoomReady(
    roomCode: json['roomCode'] as String,
    selfId: json['selfId'] as String,
    hostId: json['hostId'] as String,
    isHost: json['isHost'] as bool,
    locked: json['locked'] as bool? ?? false,
    peers: (json['peers'] as List? ?? const [])
        .map((v) => SignalingPeer.fromJson(_map(v)))
        .toList(),
    iceServers: (json['iceServers'] as List? ?? const [])
        .map((v) => IceServerConfig.fromJson(_map(v)))
        .toList(),
  );
}

class SignalingException implements Exception {
  final String code;
  final String message;

  const SignalingException(this.code, this.message);

  @override
  String toString() => 'SignalingException($code): $message';
}

/// Thin client for the rendezvous server. It carries only room membership,
/// SDP/ICE signaling, and TURN credentials. Gameplay never travels here.
class SignalingClient {
  final Uri url;
  WebSocketChannel? _channel;
  StreamSubscription? _subscription;
  final _events = StreamController<Map<String, dynamic>>.broadcast();
  final List<Map<String, dynamic>> _pendingEvents = [];
  Completer<RoomReady>? _roomCompleter;
  bool _closed = false;

  SignalingClient({String serverUrl = defaultSignalUrl})
    : url = Uri.parse(serverUrl);

  Stream<Map<String, dynamic>> get events => _events.stream;

  List<Map<String, dynamic>> takePendingEvents() {
    final copy = List<Map<String, dynamic>>.from(_pendingEvents);
    _pendingEvents.clear();
    return copy;
  }

  Future<void> connect() async {
    if (_channel != null) return;
    final channel = WebSocketChannel.connect(url);
    _channel = channel;
    await channel.ready;
    _subscription = channel.stream.listen(
      _onRawMessage,
      onError: (Object error, StackTrace stack) {
        _failPending('socket_error', error.toString());
        _dispatchEvent({'type': 'socket_error', 'message': error.toString()});
      },
      onDone: () {
        _failPending('socket_closed', 'The signaling connection closed.');
        _dispatchEvent({'type': 'socket_closed'});
      },
      cancelOnError: false,
    );
  }

  Future<RoomReady> createRoom({required String displayName}) async {
    await connect();
    return _requestRoom({'type': 'create', 'name': _cleanName(displayName)});
  }

  Future<RoomReady> joinRoom({
    required String roomCode,
    required String displayName,
  }) async {
    await connect();
    return _requestRoom({
      'type': 'join',
      'roomCode': normalizeRoomCode(roomCode),
      'name': _cleanName(displayName),
    });
  }

  Future<RoomReady> _requestRoom(Map<String, dynamic> message) async {
    if (_roomCompleter != null && !_roomCompleter!.isCompleted) {
      throw StateError('A room request is already in progress.');
    }
    final completer = Completer<RoomReady>();
    _roomCompleter = completer;
    send(message);
    return completer.future.timeout(
      const Duration(seconds: 12),
      onTimeout: () {
        if (!completer.isCompleted) {
          completer.completeError(
            const SignalingException(
              'timeout',
              'The signaling server did not answer in time.',
            ),
          );
        }
        throw const SignalingException(
          'timeout',
          'The signaling server did not answer in time.',
        );
      },
    );
  }

  void sendSignal(String peerId, Map<String, dynamic> signal) {
    send({'type': 'signal', 'to': peerId, 'signal': signal});
  }

  void setRoomLocked(bool locked) {
    send({'type': 'lock', 'locked': locked});
  }

  void send(Map<String, dynamic> message) {
    final channel = _channel;
    if (channel == null) {
      throw StateError('SignalingClient is not connected.');
    }
    channel.sink.add(jsonEncode(message));
  }

  void _onRawMessage(Object? raw) {
    Map<String, dynamic> message;
    try {
      message = _map(jsonDecode(raw.toString()));
    } catch (_) {
      return;
    }

    final type = message['type'];
    if (type == 'room_ready') {
      final room = RoomReady.fromJson(message);
      final completer = _roomCompleter;
      if (completer != null && !completer.isCompleted) {
        completer.complete(room);
      }
    } else if (type == 'error') {
      final exception = SignalingException(
        message['code'] as String? ?? 'server_error',
        message['message'] as String? ?? 'Unknown signaling error.',
      );
      final completer = _roomCompleter;
      if (completer != null && !completer.isCompleted) {
        completer.completeError(exception);
      }
    }

    if (type == 'room_ready') {
      if (!_events.isClosed) _events.add(message);
    } else {
      _dispatchEvent(message);
    }
  }

  void _dispatchEvent(Map<String, dynamic> message) {
    if (!_events.hasListener) _pendingEvents.add(message);
    if (!_events.isClosed) _events.add(message);
  }

  void _failPending(String code, String message) {
    final completer = _roomCompleter;
    if (completer != null && !completer.isCompleted) {
      completer.completeError(SignalingException(code, message));
    }
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    await _subscription?.cancel();
    await _channel?.sink.close();
    await _events.close();
  }
}

String normalizeRoomCode(String value) =>
    value.toUpperCase().replaceAll(RegExp(r'[^A-Z0-9]'), '').trim();

String _cleanName(String value) {
  final cleaned = value.trim().replaceAll(RegExp(r'\s+'), ' ');
  if (cleaned.isEmpty) return 'Friend';
  return cleaned.length <= 24 ? cleaned : cleaned.substring(0, 24);
}
