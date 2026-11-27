import 'dart:async';
import 'dart:convert';

import 'package:dart_nostr/dart_nostr.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import 'identity.dart';
import 'network_config.dart';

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

/// STUN-only by design: public STUN servers in `network_config.dart`, no
/// TURN, no server of ours. When two peers cannot connect directly the app
/// says so instead of relaying their media.
List<IceServerConfig> localIceServers() => [
  IceServerConfig(urls: List.of(defaultStunUrls)),
];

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

/// Peer-to-peer rendezvous for one Scum room, over public Nostr relays.
///
/// There is no server of ours: every install has a secp256k1 identity
/// (see [ScumIdentity]) and a peer IS its pubkey. This client publishes to
/// every configured relay and reads from all of them:
///
///  * kind 20000 `join` events carry only the room code tag, the joining
///    pubkey and the display name - identity data that is public on Nostr
///    by definition;
///  * everything else - SDP offers/answers, ICE candidates, roster updates,
///    invites - is an ephemeral kind 20001 event NIP-44 encrypted to the
///    recipient's pubkey, so relays see only ciphertext and never game
///    state or media.
///
/// Rooms keep their short codes: a room code maps to a `t` tag the host
/// listens on. Gameplay never transits a relay; it rides the WebRTC game
/// data channel of [PeerMesh].
class SignalingClient {
  static const joinKind = 20000;
  static const messageKind = 20001;
  /// Discover seek event (see `discover.dart`): ephemeral, signed, public.
  static const discoverKind = 20002;
  static const discoverTag = 'swf-discover-v1';

  final ScumIdentity identity;
  final List<String> relays;

  final List<_RelayLink> _links = [];
  final _events = StreamController<Map<String, dynamic>>.broadcast();
  final List<Map<String, dynamic>> _pendingEvents = [];
  final Set<String> _seenEventIds = {};
  final List<String> _inboxSubs = [];

  // Host state.
  String? _roomCode;
  final Map<String, SignalingPeer> _members = {};
  bool _locked = false;

  // Guest state while a join is in flight.
  String? _expectedRoomCode;
  String? _hostPubkey;

  bool _closed = false;

  SignalingClient({
    required this.identity,
    List<String>? relays,
  }) : relays = relays ?? nostrRelays;

  Stream<Map<String, dynamic>> get events => _events.stream;

  String get selfPubkey => identity.pubkey;

  /// Room codes stay: the active room's code, or null while not hosting.
  String? get roomCode => _roomCode;

  List<Map<String, dynamic>> takePendingEvents() {
    final copy = List<Map<String, dynamic>>.from(_pendingEvents);
    _pendingEvents.clear();
    return copy;
  }

  /// Connects to every relay and opens the personal inbox subscription
  /// (ephemeral events tagged `p` with our pubkey). Idempotent.
  Future<void> connect() async {
    if (_links.isNotEmpty) return;
    for (final url in relays) {
      try {
        final link = _RelayLink(url);
        await link.dial();
        link.channel.stream.listen(
          (raw) => _onRaw(link, raw),
          onError: (Object _) {},
          cancelOnError: false,
        );
        _links.add(link);
      } catch (_) {
        // One unreachable relay is survivable; the app needs one that works.
      }
    }
    if (_links.isEmpty) {
      throw const SignalingException(
        'no_relays',
        'Could not reach any Nostr relay. Check the network.',
      );
    }
    final filter = {
      'kinds': [messageKind],
      '#p': [selfPubkey],
      'limit': 100,
    };
    final subId = 'swf-inbox-${ScumIdentity.randomRoomCode()}';
    _inboxSubs.add(subId);
    for (final link in _links) {
      link.send(jsonEncode(['REQ', subId, filter]));
    }
  }

  Future<RoomReady> createRoom({required String displayName}) async {
    await connect();
    _roomCode = ScumIdentity.randomRoomCode();
    _locked = false;
    _members[selfPubkey] = SignalingPeer(
      id: selfPubkey,
      name: ScumIdentity.cleanName(displayName),
      isHost: true,
    );
    final filter = {
      'kinds': [joinKind],
      '#t': [_roomCode!],
      'limit': 100,
    };
    final subId = 'swf-join-$_roomCode';
    _inboxSubs.add(subId);
    for (final link in _links) {
      link.send(jsonEncode(['REQ', subId, filter]));
    }
    return RoomReady(
      roomCode: _roomCode!,
      selfId: selfPubkey,
      hostId: selfPubkey,
      isHost: true,
      locked: false,
      peers: [_members[selfPubkey]!],
      iceServers: localIceServers(),
    );
  }

  Future<RoomReady> joinRoom({
    required String roomCode,
    required String displayName,
  }) async {
    await connect();
    final code = normalizeRoomCode(roomCode);
    final completer = Completer<RoomReady>();
    _welcomeCompleter = completer;
    _expectedRoomCode = code;
    send(
      jsonEncode([
        'EVENT',
        _signed(joinKind, {'t': code}, jsonEncode({
          'pubkey': selfPubkey,
          'name': ScumIdentity.cleanName(displayName),
        })),
      ]),
    );
    try {
      return await completer.future.timeout(
        const Duration(seconds: 12),
        onTimeout: () {
          throw const SignalingException(
            'timeout',
            'Nobody answered that room code. Check with your friend.',
          );
        },
      );
    } finally {
      if (identical(_welcomeCompleter, completer)) {
        _welcomeCompleter = null;
        _expectedRoomCode = null;
      }
    }
  }

  Completer<RoomReady>? _welcomeCompleter;

  void sendSignal(String peerId, Map<String, dynamic> signal) {
    unawaited(
      _sendEncrypted(peerId, {'type': 'signal', 'signal': signal}),
    );
  }

  Future<void> setRoomLocked(bool locked) async {
    if (_roomCode == null || !isHosting) return;
    _locked = locked;
    for (final member in _members.keys) {
      if (member == selfPubkey) continue;
      await _sendEncrypted(member, {'type': 'room_locked', 'locked': locked});
    }
  }

  bool get isHosting => _roomCode != null && _members[selfPubkey]?.isHost == true;

  /// "Invite" on the friends screen: an encrypted invite event to that
  /// pubkey. The friend's app shows Join/Decline when it reads it.
  Future<void> sendInvite(String friendPubkey) async {
    final code = _roomCode;
    if (code == null) {
      throw StateError('Invite needs an open room. Host a game first.');
    }
    await _sendEncrypted(friendPubkey, {
      'type': 'room_invite',
      'roomCode': code,
      'name': identity.displayName,
    });
  }

  /// The invited friend's answer: join true, decline false.
  Future<void> respondToInvite(
    String hostPubkey,
    bool accepted,
  ) => _sendEncrypted(hostPubkey, {
    'type': 'invite_response',
    'accepted': accepted,
  });

  /// Opens an extra subscription for the shared Discover feed (kind 20002,
  /// fixed `t` tag). Idempotent; events arrive as `discover_seek`.
  void subscribeDiscover() {
    final filter = {
      'kinds': [discoverKind],
      '#t': [discoverTag],
      'limit': 100,
    };
    final subId = 'swf-discover-${ScumIdentity.randomRoomCode()}';
    _inboxSubs.add(subId);
    for (final link in _links) {
      link.send(jsonEncode(['REQ', subId, filter]));
    }
  }

  /// Publishes one signed Discover seek event (the signature IS the proof
  /// of liveness: whoever wants a game signs it with their identity key).
  void publishDiscoverSeek(Map<String, dynamic> payload) {
    send(
      jsonEncode([
        'EVENT',
        _signed(discoverKind, {'t': discoverTag}, jsonEncode(payload)),
      ]),
    );
  }

  void send(String rawJson) {
    if (_links.isEmpty) {
      throw StateError('SignalingClient is not connected.');
    }
    for (final link in _links) {
      link.send(rawJson);
    }
  }

  Future<void> _sendEncrypted(
    String recipientPubkey,
    Map<String, dynamic> payload,
  ) async {
    final ciphertext = Nip44.encryptMessage(
      plaintext: jsonEncode(payload),
      senderPrivateKeyHex: identity.keys.private,
      recipientPublicKeyHex: recipientPubkey,
    );
    send(
      jsonEncode([
        'EVENT',
        _signed(messageKind, {'p': recipientPubkey}, ciphertext),
      ]),
    );
  }

  Map<String, dynamic> _signed(
    int kind,
    Map<String, String> tags,
    String content,
  ) {
    final event = NostrEvent.fromPartialData(
      kind: kind,
      content: content,
      keyPairs: identity.keys,
      tags: [for (final entry in tags.entries) [entry.key, entry.value]],
    );
    return {
      'id': event.id,
      'pubkey': event.pubkey,
      'created_at': event.createdAt!.millisecondsSinceEpoch ~/ 1000,
      'kind': event.kind,
      'tags': event.tags,
      'content': event.content,
      'sig': event.sig,
    };
  }

  void _onRaw(_RelayLink link, Object? raw) {
    List<dynamic> message;
    try {
      final decoded = jsonDecode(raw.toString());
      if (decoded is! List) return;
      message = decoded;
    } catch (_) {
      return;
    }
    if (message.isEmpty) return;
    switch (message[0]) {
      case 'EVENT':
        if (message.length < 3) return;
        _handleRelayEvent(message[1].toString(), Map<String, dynamic>.from(message[2] as Map));
      case 'NOTICE':
        _dispatchEvent({'type': 'notice', 'message': message.length > 1 ? message[1].toString() : ''});
      default:
        // OK / EOSE / CLOSED receipts: relays are public infrastructure,
        // nothing to do for them beyond keeping the connection alive.
        break;
    }
  }

  void _handleRelayEvent(String subId, Map<String, dynamic> wire) {
    final id = wire['id'] as String?;
    if (id == null) return;
    if (!_seenEventIds.add(id)) return;
    if (_seenEventIds.length > 4000) {
      _seenEventIds.remove(id); // Keep the dedupe set bounded.
    }

    final pubkey = wire['pubkey'] as String? ?? '';
    final kind = wire['kind'] as int? ?? 0;
    final createdAtSeconds = wire['created_at'] as int? ?? 0;
    final content = wire['content'] as String? ?? '';
    final tags = [
      for (final tag in (wire['tags'] as List? ?? const []))
        (tag as List).map((v) => v.toString()).toList(),
    ];
    final sig = wire['sig'] as String? ?? '';

    // Reject forged events: the id must hash the signed fields and the
    // BIP-340 signature must verify.
    final expectedId = NostrEvent.getEventId(
      kind: kind,
      content: content,
      createdAt: DateTime.fromMillisecondsSinceEpoch(createdAtSeconds * 1000),
      tags: tags,
      pubkey: pubkey,
    );
    if (expectedId != id ||
        !NostrKeyPairs.verify(pubkey, id, sig)) {
      return;
    }

    if (kind == joinKind) {
      _handleJoinHello(tags, content);
      return;
    }
    if (kind == messageKind) {
      _handleInboxMessage(pubkey, createdAtSeconds, content);
      return;
    }
    if (kind == discoverKind) {
      Map<String, dynamic> seek;
      try {
        seek = _map(jsonDecode(content));
      } catch (_) {
        return; // A seek we cannot parse is not a seeker.
      }
      _dispatchEvent({
        'type': 'discover_seek',
        'from': pubkey,
        'createdAt': createdAtSeconds,
        'seek': seek,
      });
    }
  }

  void _handleJoinHello(List<List<String>> tags, String content) {
    if (_roomCode == null) return;
    final tagged = [
      for (final tag in tags)
        if (tag.isNotEmpty && tag[0] == 't') tag.length > 1 ? tag[1] : '',
    ];
    if (!tagged.contains(_roomCode)) return;
    Map<String, dynamic> hello;
    try {
      hello = _map(jsonDecode(content));
    } catch (_) {
      return;
    }
    final pubkey = hello['pubkey'] as String? ?? '';
    final name = hello['name'] as String? ?? 'Friend';
    if (pubkey.isEmpty || pubkey.length != 64 || _members.containsKey(pubkey)) {
      return;
    }
    if (_locked) {
      unawaited(
        _sendEncrypted(pubkey, {
          'type': 'join_error',
          'message': 'That game has already started.',
        }),
      );
      return;
    }
    _members[pubkey] = SignalingPeer(id: pubkey, name: name, isHost: false);
    final roster = [
      for (final peer in _members.values) {
        'pubkey': peer.id,
        'name': peer.name,
        'isHost': peer.isHost,
      },
    ];
    // Welcome goes to the newcomer; the rest of the room hears peer_joined.
    unawaited(
      _sendEncrypted(pubkey, {
        'type': 'welcome',
        'roomCode': _roomCode,
        'hostPubkey': selfPubkey,
        'hostName': _members[selfPubkey]?.name ?? 'Host',
        'peers': roster
            .where((p) => (p['pubkey'] as String) != pubkey)
            .toList(),
        'locked': _locked,
      }),
    );
    for (final member in _members.keys.toList()) {
      if (member == pubkey || member == selfPubkey) continue;
      unawaited(
        _sendEncrypted(member, {
          'type': 'peer_joined',
          'peer': {'pubkey': pubkey, 'name': name},
        }),
      );
    }
    _dispatchEvent({
      'type': 'peer_joined',
      'peer': {'id': pubkey, 'name': name, 'isHost': false},
    });
  }

  void _handleInboxMessage(String from, int createdAtSeconds, String content) {
    String plaintext;
    try {
      plaintext = Nip44.decryptMessage(
        payload: content,
        recipientPrivateKeyHex: identity.keys.private,
        senderPublicKeyHex: from,
      );
    } catch (_) {
      return; // Not for us, or corrupt.
    }
    Map<String, dynamic> payload;
    try {
      payload = _map(jsonDecode(plaintext));
    } catch (_) {
      return;
    }
    final ageSeconds =
        DateTime.now().millisecondsSinceEpoch ~/ 1000 - createdAtSeconds;

    switch (payload['type']) {
      case 'welcome':
        final completer = _welcomeCompleter;
        if (completer == null || completer.isCompleted) return;
        if (payload['roomCode'] != _expectedRoomCode) return;
        final peers = <SignalingPeer>[
          SignalingPeer(
            id: payload['hostPubkey'] as String? ?? '',
            name: payload['hostName'] as String? ?? 'Host',
            isHost: true,
          ),
          for (final raw in (payload['peers'] as List? ?? const []))
            SignalingPeer(
              id: (raw as Map)['pubkey'] as String? ?? '',
              name: raw['name'] as String? ?? 'Friend',
              isHost: raw['isHost'] as bool? ?? false,
            ),
        ];
        for (final peer in peers) {
          _members[peer.id] = peer;
        }
        _hostPubkey = peers.first.id;
        completer.complete(
          RoomReady(
            roomCode: payload['roomCode'] as String? ?? '',
            selfId: selfPubkey,
            hostId: peers.first.id,
            isHost: false,
            locked: payload['locked'] as bool? ?? false,
            peers: peers,
            iceServers: localIceServers(),
          ),
        );
      case 'join_error':
        final completer = _welcomeCompleter;
        if (completer != null && !completer.isCompleted) {
          completer.completeError(
            SignalingException('room_locked', payload['message'] as String? ?? 'Cannot join.'),
          );
        }
      case 'peer_joined':
        final peer = _map(payload['peer']);
        final pubkey = peer['pubkey'] as String? ?? '';
        if (pubkey.isEmpty || ageSeconds > 300) return;
        _members[pubkey] = SignalingPeer(
          id: pubkey,
          name: peer['name'] as String? ?? 'Friend',
          isHost: false,
        );
        _dispatchEvent({
          'type': 'peer_joined',
          'peer': {
            'id': pubkey,
            'name': peer['name'] as String? ?? 'Friend',
            'isHost': false,
          },
        });
      case 'peer_left':
        final pubkey = payload['pubkey'] as String? ?? '';
        _members.remove(pubkey);
        // The host passes a guest's goodbye on to the rest of the room.
        if (isHosting && pubkey != selfPubkey) {
          for (final member in _members.keys) {
            if (member == selfPubkey) continue;
            unawaited(_sendEncrypted(member, {'type': 'peer_left', 'pubkey': pubkey}));
          }
        }
        _dispatchEvent({'type': 'peer_left', 'peerId': pubkey});
      case 'room_locked':
        _locked = payload['locked'] as bool? ?? false;
      case 'room_closed':
        _members.removeWhere((_, peer) => !peer.isHost);
        _dispatchEvent({'type': 'room_closed'});
      case 'signal':
        if (ageSeconds > 300) return; // Stale SDP/ICE from a past match.
        _dispatchEvent({
          'type': 'signal',
          'from': from,
          'signal': Map<String, dynamic>.from(payload['signal'] as Map),
        });
      case 'room_invite':
        _dispatchEvent({
          'type': 'room_invite',
          'from': from,
          'name': payload['name'] as String? ?? 'Friend',
          'roomCode': payload['roomCode'] as String? ?? '',
        });
      case 'invite_response':
        _dispatchEvent({
          'type': 'invite_response',
          'from': from,
          'accepted': payload['accepted'] as bool? ?? false,
        });
    }
  }

  void _dispatchEvent(Map<String, dynamic> message) {
    if (!_events.hasListener) _pendingEvents.add(message);
    if (!_events.isClosed) _events.add(message);
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    if (_roomCode != null) {
      if (isHosting) {
        for (final member in _members.keys) {
          if (member == selfPubkey) continue;
          await _sendEncrypted(member, {'type': 'room_closed'});
        }
      } else {
        // A guest leaving tells the host to seat a cat in its place.
        final host = _hostPubkey;
        if (host != null && host.isNotEmpty) {
          await _sendEncrypted(host, {
            'type': 'peer_left',
            'pubkey': selfPubkey,
          });
        }
      }
    }
    for (final link in _links) {
      await link.close();
    }
    _links.clear();
    await _events.close();
  }
}

String normalizeRoomCode(String value) =>
    value.toUpperCase().replaceAll(RegExp(r'[^A-Z0-9]'), '').trim();

class _RelayLink {
  final String url;
  WebSocketChannel? _channel;

  _RelayLink(this.url);

  WebSocketChannel get channel => _channel!;

  Future<void> dial() async {
    final channel = WebSocketChannel.connect(Uri.parse(url));
    await channel.ready;
    _channel = channel;
  }

  void send(String raw) => _channel?.sink.add(raw);

  Future<void> close() async {
    await _channel?.sink.close();
    _channel = null;
  }
}
