import 'dart:async';
import 'dart:convert';

import 'package:flutter_webrtc/flutter_webrtc.dart';

import 'scum_transport.dart';
import 'signaling_client.dart';

class GameChannelMessage {
  final String peerId;
  final Map<String, dynamic> message;

  const GameChannelMessage(this.peerId, this.message);
}

/// A four-person, audio-only WebRTC mesh.
///
/// Every pair of human players gets an encrypted WebRTC audio connection.
/// The host additionally opens a reliable ordered `game` data channel to each
/// guest. Game state therefore does not transit the signaling server.
class PeerMesh implements ScumTransport {
  final SignalingClient signaling;
  final RoomReady room;

  final Map<String, RTCPeerConnection> _peers = {};
  final Map<String, RTCDataChannel> _gameChannels = {};
  final Map<String, List<RTCIceCandidate>> _pendingCandidates = {};
  final _gameMessages = StreamController<GameChannelMessage>.broadcast();
  final _events = StreamController<Map<String, dynamic>>.broadcast();

  StreamSubscription<Map<String, dynamic>>? _signalSubscription;
  MediaStream? _localStream;
  bool _muted = false;
  bool _closed = false;

  PeerMesh({required this.signaling, required this.room});

  Stream<GameChannelMessage> get gameMessages => _gameMessages.stream;
  Stream<Map<String, dynamic>> get events => _events.stream;
  bool get muted => _muted;
  bool get isHost => room.isHost;
  String get selfId => room.selfId;
  String get hostId => room.hostId;

  Future<void> start() async {
    // SignalingClient buffers RTC offers/peer-joined events while nobody is
    // listening, so it is safe to resolve microphone permission first. That
    // guarantees any peer connection we create can include the local audio
    // track in its initial SDP instead of needing a renegotiation. Gameplay
    // still works if microphone access is denied.
    try {
      _localStream = await navigator.mediaDevices.getUserMedia({
        'audio': {
          'echoCancellation': true,
          'noiseSuppression': true,
          'autoGainControl': true,
        },
        'video': false,
      });
    } catch (error) {
      _emit({'type': 'voice_error', 'message': error.toString()});
    }

    _signalSubscription = signaling.events.listen(_handleSignalingEvent);
    for (final event in signaling.takePendingEvents()) {
      await _handleSignalingEvent(event);
    }

    // Existing members initiate connections to a newcomer. The newcomer gets
    // their offers through signaling and answers them. This deterministic rule
    // avoids offer glare.
    for (final peer in room.peers) {
      if (peer.id != selfId && _shouldInitiateTo(peer.id)) {
        await _createOffer(peer.id);
      }
    }
  }

  bool _shouldInitiateTo(String peerId) {
    // At initial room_ready, a newly joined client sees existing peers but must
    // wait for their offers. The host's first room has no peers. Connections
    // after start are triggered by peer_joined on existing clients.
    return false;
  }

  Future<void> _handleSignalingEvent(Map<String, dynamic> event) async {
    switch (event['type']) {
      case 'peer_joined':
        final peer = SignalingPeer.fromJson(
          Map<String, dynamic>.from(event['peer'] as Map),
        );
        if (peer.id != selfId) {
          await _createOffer(peer.id);
        }
        _emit(event);
        break;
      case 'peer_left':
        await removePeer(event['peerId'] as String);
        _emit(event);
        break;
      case 'signal':
        final from = event['from'] as String;
        final signal = Map<String, dynamic>.from(event['signal'] as Map);
        await _handleRtcSignal(from, signal);
        break;
      default:
        // Surface room/socket lifecycle events to the lobby through the mesh.
        // This keeps one signaling subscriber and avoids losing events while
        // microphone permission is being resolved.
        _emit(event);
        break;
    }
  }

  Map<String, dynamic> get _configuration => {
    'sdpSemantics': 'unified-plan',
    'iceServers': [for (final server in room.iceServers) server.toWebRtcJson()],
  };

  Future<RTCPeerConnection> _peerFor(String peerId) async {
    final existing = _peers[peerId];
    if (existing != null) return existing;

    final pc = await createPeerConnection(_configuration);
    _peers[peerId] = pc;
    _pendingCandidates.putIfAbsent(peerId, () => []);

    final stream = _localStream;
    if (stream != null) {
      for (final track in stream.getAudioTracks()) {
        await pc.addTrack(track, stream);
      }
    }

    pc.onIceCandidate = (candidate) {
      if (candidate.candidate == null) return;
      signaling.sendSignal(peerId, {
        'kind': 'ice',
        'candidate': candidate.candidate,
        'sdpMid': candidate.sdpMid,
        'sdpMLineIndex': candidate.sdpMLineIndex,
      });
    };

    pc.onConnectionState = (state) {
      _emit({
        'type': 'peer_connection_state',
        'peerId': peerId,
        'state': state.toString(),
      });
    };

    pc.onDataChannel = (channel) {
      if (channel.label == 'game') {
        _attachGameChannel(peerId, channel);
      }
    };

    // Native WebRTC audio tracks are played by the platform audio device.
    pc.onTrack = (event) {
      if (event.track.kind == 'audio') {
        event.track.enabled = true;
        _emit({'type': 'remote_audio', 'peerId': peerId});
      }
    };

    return pc;
  }

  Future<void> _createOffer(String peerId) async {
    if (_peers.containsKey(peerId)) return;
    final pc = await _peerFor(peerId);

    if (isHost) {
      final init = RTCDataChannelInit()..ordered = true;
      final channel = await pc.createDataChannel('game', init);
      _attachGameChannel(peerId, channel);
    }

    final offer = await pc.createOffer({
      'offerToReceiveAudio': true,
      'offerToReceiveVideo': false,
    });
    await pc.setLocalDescription(offer);
    signaling.sendSignal(peerId, {
      'kind': 'sdp',
      'type': offer.type,
      'sdp': offer.sdp,
    });
  }

  Future<void> _handleRtcSignal(
    String peerId,
    Map<String, dynamic> signal,
  ) async {
    final kind = signal['kind'];
    if (kind == 'sdp') {
      final pc = await _peerFor(peerId);
      final description = RTCSessionDescription(
        signal['sdp'] as String?,
        signal['type'] as String?,
      );
      await pc.setRemoteDescription(description);
      await _flushCandidates(peerId, pc);

      if (signal['type'] == 'offer') {
        final answer = await pc.createAnswer({
          'offerToReceiveAudio': true,
          'offerToReceiveVideo': false,
        });
        await pc.setLocalDescription(answer);
        signaling.sendSignal(peerId, {
          'kind': 'sdp',
          'type': answer.type,
          'sdp': answer.sdp,
        });
      }
    } else if (kind == 'ice') {
      final candidate = RTCIceCandidate(
        signal['candidate'] as String?,
        signal['sdpMid'] as String?,
        signal['sdpMLineIndex'] as int?,
      );
      final pc = _peers[peerId];
      if (pc == null || await pc.getRemoteDescription() == null) {
        _pendingCandidates.putIfAbsent(peerId, () => []).add(candidate);
      } else {
        await pc.addCandidate(candidate);
      }
    }
  }

  Future<void> _flushCandidates(String peerId, RTCPeerConnection pc) async {
    final pending = _pendingCandidates[peerId] ?? const <RTCIceCandidate>[];
    for (final candidate in pending) {
      await pc.addCandidate(candidate);
    }
    _pendingCandidates[peerId] = [];
  }

  void _attachGameChannel(String peerId, RTCDataChannel channel) {
    _gameChannels[peerId] = channel;
    channel.onDataChannelState = (state) {
      _emit({
        'type': 'game_channel_state',
        'peerId': peerId,
        'state': state.toString(),
      });
    };
    channel.onMessage = (message) {
      if (message.isBinary) return;
      try {
        final decoded = jsonDecode(message.text);
        final value = Map<String, dynamic>.from(decoded as Map);
        if (!_gameMessages.isClosed) {
          _gameMessages.add(GameChannelMessage(peerId, value));
        }
      } catch (_) {
        // Ignore malformed peer messages; the host also validates every game
        // command against the canonical rules model.
      }
    };
  }

  bool hasGameChannel(String peerId) => _gameChannels.containsKey(peerId);

  Future<bool> sendGame(String peerId, Map<String, dynamic> message) async {
    final channel = _gameChannels[peerId];
    if (channel == null ||
        channel.state != RTCDataChannelState.RTCDataChannelOpen) {
      return false;
    }
    await channel.send(RTCDataChannelMessage(jsonEncode(message)));
    return true;
  }

  Future<bool> sendGameToHost(Map<String, dynamic> message) =>
      sendGame(hostId, message);

  /// The reliable ordered WebRTC `game` data channel is this room's
  /// [ScumTransport]: `ScumNetworkHost` sends every peer message through it.
  @override
  Future<bool> send(String peerId, Map<String, dynamic> message) =>
      sendGame(peerId, message);

  void setMuted(bool muted) {
    _muted = muted;
    for (final track in _localStream?.getAudioTracks() ?? const []) {
      track.enabled = !muted;
    }
    _emit({'type': 'mute_changed', 'muted': muted});
  }

  void toggleMuted() => setMuted(!_muted);

  Future<void> removePeer(String peerId) async {
    final channel = _gameChannels.remove(peerId);
    await channel?.close();
    final pc = _peers.remove(peerId);
    await pc?.close();
    _pendingCandidates.remove(peerId);
    _emit({'type': 'peer_removed', 'peerId': peerId});
  }

  void _emit(Map<String, dynamic> event) {
    if (!_events.isClosed) _events.add(event);
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    await _signalSubscription?.cancel();
    for (final id in _peers.keys.toList()) {
      await removePeer(id);
    }
    for (final track in _localStream?.getTracks() ?? const []) {
      await track.stop();
    }
    await _localStream?.dispose();
    await _gameMessages.close();
    await _events.close();
  }
}
