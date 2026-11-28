import 'dart:async';
import 'dart:convert';

import 'package:flutter_webrtc/flutter_webrtc.dart';

import 'online_call.dart';
import 'network_quality.dart';
import 'scum_transport.dart';
import 'signaling_client.dart';

class GameChannelMessage {
  final String peerId;
  final Map<String, dynamic> message;

  const GameChannelMessage(this.peerId, this.message);
}

/// A four-person, audio+video WebRTC mesh.
///
/// Every pair of human players gets an encrypted WebRTC audio connection, and
/// each human opponent's seat also carries a small camera stream (320x240 at
/// up to 15 fps, capped at ~300 kbps) so friends can see each other at the
/// table. The host additionally opens a reliable ordered `game` data channel
/// to each guest. Game state therefore does not transit the signaling server.
class PeerMesh implements ScumTransport, OnlineCall {
  /// Seat videos stay small: a 4-person mesh means up to three outgoing
  /// video streams per device.
  static const videoMaxBitrateBps = 300000;
  static const videoWidth = 320;
  static const videoHeight = 240;
  static const videoMaxFps = 15;

  /// Inbound audio above this level (0..1) counts as "they are speaking".
  static const speakingAudioLevel = 0.03;

  final SignalingClient signaling;
  final RoomReady room;

  final Map<String, RTCPeerConnection> _peers = {};
  final Map<String, RTCDataChannel> _gameChannels = {};
  final Map<String, List<RTCIceCandidate>> _pendingCandidates = {};
  final _gameMessages = StreamController<GameChannelMessage>.broadcast();
  final _events = StreamController<Map<String, dynamic>>.broadcast();

  StreamSubscription<Map<String, dynamic>>? _signalSubscription;
  MediaStream? _localStream;
  MediaStreamTrack? _audioTrack;
  MediaStreamTrack? _videoTrack;
  final Map<String, RTCRtpSender> _audioSenders = {};
  final Map<String, RTCRtpSender> _videoSenders = {};
  final Map<String, MediaStream> _remoteStreams = {};
  final Map<String, MediaStreamTrack> _remoteAudioTracks = {};
  final Map<String, MediaStreamTrack> _remoteVideoTracks = {};
  final Map<String, RTCVideoRenderer> _videoRenderers = {};
  final Map<String, PeerCallState> _callStates = {};
  final Map<String, NetworkQualityEvaluator> _qualityEvaluators = {};

  /// Test seam: when set, the per-peer link numbers come from here instead of
  /// WebRTC, and these peer ids are polled for quality even without a live
  /// connection, so the network-quality path needs no network at all.
  Map<String, PeerLinkStats>? _testStats;
  RTCVideoRenderer? _selfRenderer;
  Timer? _speakingTimer;

  bool _muted = false;
  bool _pushToTalk = false;
  bool _talkHeld = false;
  bool _micLive = false;
  bool _cameraEnabled = true;
  bool _cameraAvailable = false;
  bool _selfSpeaking = false;
  bool _callLeft = false;
  bool _closed = false;

  /// Devices remembered from settings, applied before the first capture.
  String? preferredMicDeviceId;
  String? preferredCameraDeviceId;

  PeerMesh({required this.signaling, required this.room});

  /// Whether the microphone must not transmit right now. With push-to-talk
  /// off this is exactly the user's own mute; with it on the mic is silent
  /// unless the Talk button is held (the hold wins over the user's mute
  /// only during the hold; releasing re-mutes).
  bool get _micSilenced => _pushToTalk ? !_talkHeld : _muted;

  Stream<GameChannelMessage> get gameMessages => _gameMessages.stream;
  Stream<Map<String, dynamic>> get events => _events.stream;
  bool get muted => _muted;
  bool get isHost => room.isHost;
  String get selfId => room.selfId;
  String get hostId => room.hostId;

  Future<void> start() async {
    // SignalingClient buffers RTC offers/peer-joined events while nobody is
    // listening, so it is safe to resolve microphone and camera permission
    // first. That guarantees any peer connection we create can include the
    // local tracks in its initial SDP instead of needing a renegotiation.
    // Gameplay still works if camera or microphone access is denied.
    await _capture();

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

    _speakingTimer = Timer.periodic(
      const Duration(seconds: 1),
      (_) => _pollSpeaking(),
    );
  }

  /// Capture microphone (always) and camera (best effort). No camera on the
  /// device or permission denied -> voice only, never a crash.
  Future<void> _capture() async {
    final previousStream = _localStream;
    final audio = {
      'echoCancellation': true,
      'noiseSuppression': true,
      'autoGainControl': true,
      if (preferredMicDeviceId != null)
        'deviceId': {'exact': preferredMicDeviceId},
    };
    final video = {
      'width': {'ideal': videoWidth},
      'height': {'ideal': videoHeight},
      'frameRate': {'ideal': videoMaxFps, 'max': videoMaxFps},
      if (preferredCameraDeviceId != null)
        'deviceId': {'exact': preferredCameraDeviceId},
    };

    MediaStream? stream;
    try {
      stream = await navigator.mediaDevices.getUserMedia({
        'audio': audio,
        'video': video,
      });
      if (stream.getVideoTracks().isEmpty) {
        // Some platforms answer the video request with no track instead of
        // failing; fall back to audio only.
        await _stopCapture(stream);
        stream = null;
        throw StateError('getUserMedia returned no video track');
      }
    } catch (error) {
      _emit({'type': 'video_error', 'message': error.toString()});
      try {
        stream = await navigator.mediaDevices.getUserMedia({'audio': audio});
      } catch (audioError) {
        _emit({'type': 'voice_error', 'message': audioError.toString()});
      }
    }

    _localStream = stream;
    _audioTrack =
        (stream == null || stream.getAudioTracks().isEmpty)
        ? null
        : stream.getAudioTracks().first;
    _videoTrack = stream == null || stream.getVideoTracks().isEmpty
        ? null
        : stream.getVideoTracks().first;
    _micLive = _audioTrack != null;
    _cameraAvailable = _videoTrack != null;
    if (_audioTrack != null) _audioTrack!.enabled = !_callLeft && !_micSilenced;
    if (_videoTrack != null) _videoTrack!.enabled = _cameraEnabled && !_callLeft;
    // Callers re-attach the new tracks to every sender before this; the old
    // capture must not keep running (device switch, camera re-enable).
    await _stopCapture(previousStream);
    await _updateSelfRenderer();
    _callLeft = _localStream == null ? _callLeft : false;
  }

  Future<void> _stopCapture(MediaStream? stream) async {
    for (final track in stream?.getTracks() ?? const <MediaStreamTrack>[]) {
      await track.stop();
    }
    await stream?.dispose();
  }

  Future<void> _updateSelfRenderer() async {
    final stream = _localStream;
    if (!_cameraAvailable || stream == null) {
      await _selfRenderer?.dispose();
      _selfRenderer = null;
      return;
    }
    _selfRenderer ??= RTCVideoRenderer();
    if (_selfRenderer!.textureId == null) {
      await _selfRenderer!.initialize();
    }
    _selfRenderer!.srcObject = _cameraEnabled ? stream : null;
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
        // microphone/camera permission is being resolved.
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
        final sender = await pc.addTrack(track, stream);
        _audioSenders[peerId] = sender;
      }
      for (final track in stream.getVideoTracks()) {
        final sender = await pc.addTrack(track, stream);
        _videoSenders[peerId] = sender;
        await _capVideoBitrate(sender);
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

    // STUN-only ICE (no TURN on purpose): when two peers cannot connect
    // directly, say so in plain words instead of relaying their media.
    pc.onIceConnectionState = (state) {
      if (state == RTCIceConnectionState.RTCIceConnectionStateFailed) {
        _emit({'type': 'ice_failed', 'peerId': peerId});
      }
    };

    pc.onDataChannel = (channel) {
      if (channel.label == 'game') {
        _attachGameChannel(peerId, channel);
      }
    };

    // Native WebRTC media is rendered by the platform: audio plays through
    // the device, video feeds an RTCVideoRenderer the seat can display.
    pc.onTrack = (event) {
      final track = event.track;
      if (track.kind == 'audio') {
        track.enabled = true;
        _remoteAudioTracks[peerId] = track;
        final volume = _callStates[peerId]?.volume ?? 1.0;
        _applyVolume(track, volume: volume);
        _emit({'type': 'remote_audio', 'peerId': peerId});
      } else if (track.kind == 'video') {
        _attachRemoteVideo(peerId, track, event.streams);
      }
    };

    return pc;
  }

  /// Keep seat videos small: cap the video sender near 300 kbps.
  Future<void> _capVideoBitrate(RTCRtpSender sender) async {
    try {
      final parameters = sender.parameters;
      final encodings = parameters.encodings ??= [];
      if (encodings.isEmpty) {
        encodings.add(RTCRtpEncoding(maxBitrate: videoMaxBitrateBps));
      }
      for (final encoding in encodings) {
        encoding.maxBitrate = videoMaxBitrateBps;
      }
      await sender.setParameters(parameters);
    } catch (error) {
      _emit({'type': 'video_error', 'message': error.toString()});
    }
  }

  Future<void> _attachRemoteVideo(
    String peerId,
    MediaStreamTrack track,
    List<MediaStream> streams,
  ) async {
    _remoteVideoTracks[peerId] = track;
    final state = _state(peerId);
    track.enabled = !state.videoHiddenForYou;
    try {
      final renderer = RTCVideoRenderer();
      await renderer.initialize();
      if (streams.isNotEmpty) {
        _remoteStreams[peerId] = streams.first;
        renderer.srcObject = streams.first;
      }
      _videoRenderers[peerId] = renderer;
      await _applyVolume(track, renderer: renderer, volume: state.volume);
      _setPeerState(peerId, state.copyWith(cameraOn: true));
      _emit({'type': 'remote_video', 'peerId': peerId});
    } catch (error) {
      _emit({'type': 'video_error', 'peerId': peerId, 'message': error.toString()});
    }
  }

  Future<void> _applyVolume(
    MediaStreamTrack track, {
    RTCVideoRenderer? renderer,
    double? volume,
  }) async {
    final value = volume ?? 1.0;
    try {
      if (renderer != null) await renderer.setVolume(value);
      await Helper.setVolume(value, track);
    } catch (_) {
      // Some platforms have no per-track volume; the slider is still shown.
    }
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
      'offerToReceiveVideo': true,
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
          'offerToReceiveVideo': true,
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
      if (state.toString().contains('Open')) {
        // New peers need our current mic/camera state in their seat.
        unawaited(_announceCallState());
      }
    };
    channel.onMessage = (message) {
      if (message.isBinary) return;
      try {
        final decoded = jsonDecode(message.text);
        final value = Map<String, dynamic>.from(decoded as Map);
        if (value['type'] == 'call_state') {
          _handlePeerCallState(peerId, value);
          return;
        }
        if (!_gameMessages.isClosed) {
          _gameMessages.add(GameChannelMessage(peerId, value));
        }
      } catch (_) {
        // Ignore malformed peer messages; the host also validates every game
        // command against the canonical rules model.
      }
    };
  }

  void _handlePeerCallState(String peerId, Map<String, dynamic> value) {
    final state = _state(peerId);
    final micOn = value['micOn'] as bool? ?? state.micOn;
    final cameraOn = value['cameraOn'] as bool? ?? state.cameraOn;
    _setPeerState(
      peerId,
      state.copyWith(micOn: micOn, cameraOn: cameraOn),
    );
    _emit({
      'type': 'peer_call_state',
      'peerId': peerId,
      'micOn': micOn,
      'cameraOn': cameraOn,
    });
  }

  Future<void> _announceCallState() async {
    for (final peerId in _gameChannels.keys.toList()) {
      await sendGame(peerId, {
        'type': 'call_state',
        'peerId': selfId,
        'micOn': _micLive && !_callLeft && !_micSilenced,
        'cameraOn': _cameraAvailable && _cameraEnabled && !_callLeft,
      });
    }
  }

  bool hasGameChannel(String peerId) => _gameChannels.containsKey(peerId);

  /// Survivors' re-host (f282): point our game channel at the adopted host.
  /// The mesh already holds a WebRTC connection to every human - every pair
  /// of players shares audio and video - so the reliable ordered `game` data
  /// channel is opened on that existing connection: no new transport, no
  /// renegotiation, nothing dialed from scratch. The other side receives it
  /// through the same `onDataChannel` hook as always.
  Future<bool> openGameChannelTo(String peerId) async {
    if (_closed || peerId == selfId) return false;
    if (_gameChannels.containsKey(peerId)) return true;
    final pc = _peers[peerId];
    if (pc == null) return false;
    final init = RTCDataChannelInit()..ordered = true;
    final channel = await pc.createDataChannel('game', init);
    _attachGameChannel(peerId, channel);
    return true;
  }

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

  // ---------------------------------------------------------------- OnlineCall

  @override
  Stream<Map<String, dynamic>> get callEvents => events;

  @override
  List<String> get peers => _peers.keys.toList();

  PeerCallState _state(String peerId) =>
      _callStates.putIfAbsent(peerId, () => const PeerCallState());

  void _setPeerState(String peerId, PeerCallState state) {
    _callStates[peerId] = state;
  }

  @override
  PeerCallState stateFor(String peerId) => _state(peerId);

  @override
  RTCVideoRenderer? videoRendererFor(String peerId) {
    if (_state(peerId).videoHiddenForYou) return null;
    return _videoRenderers[peerId];
  }

  @override
  RTCVideoRenderer? get selfRenderer => _selfRenderer;

  @override
  bool get micLive => _micLive && !_callLeft;

  @override
  bool get micMuted => _muted;

  @override
  bool get cameraAvailable => _cameraAvailable && !_callLeft;

  @override
  bool get cameraEnabled => _cameraEnabled && _cameraAvailable && !_callLeft;

  @override
  bool get selfSpeaking => _selfSpeaking;

  @override
  bool get callLeft => _callLeft;

  @override
  bool get pushToTalk => _pushToTalk;

  @override
  bool get talkHeld => _talkHeld;

  @override
  Future<void> setMuted(bool muted) async {
    _muted = muted;
    final track = _audioTrack;
    if (track != null) track.enabled = !_callLeft && !_micSilenced;
    _emit({'type': 'mute_changed', 'muted': muted});
    await _announceCallState();
  }

  @override
  Future<void> setPushToTalk(bool enabled) async {
    if (_pushToTalk == enabled) return;
    _pushToTalk = enabled;
    if (enabled) {
      // With the option on the mic starts muted: only holding Talk makes it
      // live. Turning it off leaves the mic wherever the user's mute is.
      _muted = true;
    } else {
      _talkHeld = false;
    }
    final track = _audioTrack;
    if (track != null) track.enabled = !_callLeft && !_micSilenced;
    _emit({'type': 'ptt_changed', 'pushToTalk': enabled});
    await _announceCallState();
  }

  @override
  Future<void> setTalkHeld(bool held) async {
    final next = _pushToTalk ? held : false;
    if (_talkHeld == next) return;
    _talkHeld = next;
    final track = _audioTrack;
    if (track != null) track.enabled = !_callLeft && !_micSilenced;
    await _announceCallState();
  }

  /// Test seam: give the mesh a stand-in microphone track (null to remove
  /// one) so the mute and push-to-talk paths can be driven without any
  /// WebRTC capture. The track's `enabled` flag then carries the answer:
  /// the mic is live exactly while it is enabled.
  void setAudioTrackForTest(MediaStreamTrack? track) {
    _audioTrack = track;
    _micLive = track != null;
    if (track != null) track.enabled = !_callLeft && !_micSilenced;
  }

  /// Test seam: stand in for the per-peer WebRTC stats (null to clear) so the
  /// network-quality path can be driven without any WebRTC connection. Each
  /// poll feeds the given numbers for that peer to the evaluator.
  void setLinkStatsForTest(Map<String, PeerLinkStats>? stats) {
    _testStats = stats;
  }

  /// Test hook: run one poll cycle (speaking + link quality) on demand. With
  /// no live peers and the stats seam set, this touches no WebRTC at all.
  Future<void> pollForTest() => _pollSpeaking();

  void toggleMuted() {
    unawaited(setMuted(!_muted));
  }

  @override
  Future<void> setCameraEnabled(bool enabled) async {
    _cameraEnabled = enabled;
    if (enabled && _cameraAvailable && _videoTrack == null) {
      await _capture();
      await _replaceLocalTracks();
    } else if (_videoTrack != null) {
      // Disable the track for everyone; no renegotiation of the mesh.
      _videoTrack!.enabled = enabled && !_callLeft;
    }
    await _updateSelfRenderer();
    _emit({'type': 'local_video_changed', 'cameraOn': enabled});
    await _announceCallState();
  }

  @override
  Future<void> rejoinCall() async {
    if (!_callLeft) return;
    _callLeft = false;
    await _capture();
    await _replaceLocalTracks();
    _emit({'type': 'call_left', 'left': false});
    await _announceCallState();
  }

  @override
  Future<void> switchCamera() async {
    final track = _videoTrack;
    if (track == null) return;
    try {
      await Helper.switchCamera(track);
      _emit({'type': 'camera_switched'});
    } catch (error) {
      _emit({'type': 'video_error', 'message': error.toString()});
    }
  }

  @override
  Future<void> setPeerMutedForYou(String peerId, bool muted) async {
    _setPeerState(peerId, _state(peerId).copyWith(mutedForYou: muted));
    final track = _remoteAudioTracks[peerId];
    if (track != null) track.enabled = !muted;
    _emit({'type': 'peer_mute_for_you', 'peerId': peerId, 'muted': muted});
  }

  @override
  Future<void> setPeerVideoHiddenForYou(String peerId, bool hidden) async {
    _setPeerState(peerId, _state(peerId).copyWith(videoHiddenForYou: hidden));
    final track = _remoteVideoTracks[peerId];
    if (track != null) track.enabled = !hidden;
    _emit({'type': 'peer_video_hidden', 'peerId': peerId, 'hidden': hidden});
  }

  @override
  Future<void> setPeerVolume(String peerId, double volume) async {
    final clamped = volume.clamp(0.0, 1.0);
    _setPeerState(peerId, _state(peerId).copyWith(volume: clamped));
    final audioTrack = _remoteAudioTracks[peerId];
    if (audioTrack != null) {
      await _applyVolume(audioTrack, volume: clamped);
    }
    final renderer = _videoRenderers[peerId];
    final videoTrack = _remoteVideoTracks[peerId];
    if (renderer != null && videoTrack != null) {
      await _applyVolume(videoTrack, renderer: renderer, volume: clamped);
    }
    _emit({'type': 'peer_volume', 'peerId': peerId, 'volume': clamped});
  }

  @override
  Future<List<CallInputDevice>> listDevices() async {
    try {
      return [
        for (final device in await navigator.mediaDevices.enumerateDevices())
          CallInputDevice(
            kind: device.kind ?? '',
            deviceId: device.deviceId,
            label: device.label,
          ),
      ];
    } catch (_) {
      return const [];
    }
  }

  @override
  Future<bool> selectDevice(CallInputDevice device) async {
    if (device.kind == CallInputDevice.audioInput) {
      preferredMicDeviceId = device.deviceId;
    } else if (device.kind == CallInputDevice.videoInput) {
      preferredCameraDeviceId = device.deviceId;
    } else {
      // No platform speaker routing beyond speakerphone on native WebRTC.
      return false;
    }
    await _capture();
    await _replaceLocalTracks();
    _emit({'type': 'device_selected', 'kind': device.kind, 'deviceId': device.deviceId});
    await _announceCallState();
    return true;
  }

  Future<void> _replaceLocalTracks() async {
    for (final entry in _peers.entries.toList()) {
      final pc = entry.value;
      try {
        for (final sender in await pc.getSenders()) {
          final kind = sender.track?.kind;
          if (kind == 'audio' && _audioTrack != null) {
            await sender.replaceTrack(_audioTrack);
          } else if (kind == 'video' && _videoTrack != null) {
            await sender.replaceTrack(_videoTrack);
            await _capVideoBitrate(sender);
          }
        }
      } catch (_) {
        // A negotiating connection will pick the new tracks up in its next
        // SDP; the mesh itself is never renegotiated wholesale.
      }
    }
  }

  @override
  Future<void> setSpeakerphone(bool on) async {
    try {
      await Helper.setSpeakerphoneOn(on);
      _emit({'type': 'speaker_changed', 'on': on});
    } catch (_) {
      // Platform without speaker routing (desktop): no-op.
    }
  }

  Future<void> _pollSpeaking() async {
    for (final entry in _peers.entries.toList()) {
      try {
        double level = 0;
        for (final receiver in await entry.value.getReceivers()) {
          if (receiver.track?.kind != 'audio') continue;
          for (final report in await receiver.getStats()) {
            if (report.type == 'inbound-rtp') {
              final value = double.tryParse(
                report.values['audioLevel']?.toString() ?? '',
              );
              if (value != null && value > level) level = value;
            }
          }
        }
        final speaking = level > speakingAudioLevel;
        final state = _state(entry.key);
        if (state.speaking != speaking) {
          _setPeerState(entry.key, state.copyWith(speaking: speaking));
          _emit({
            'type': 'peer_speaking',
            'peerId': entry.key,
            'speaking': speaking,
          });
        }
      } catch (_) {
        // Stats are unavailable mid-negotiation; try again next second.
      }
    }

    // Per-peer link quality, on the same poll cadence. With the test seam set
    // the numbers come from it (and the peer need not have a live connection);
    // otherwise they are read from the live WebRTC stats.
    final qualityIds = <String>{
      ..._peers.keys,
      if (_testStats != null) ..._testStats!.keys,
    };
    for (final peerId in qualityIds) {
      try {
        await _updateQuality(peerId, _peers[peerId]);
      } catch (_) {
        // Stats are unavailable mid-negotiation; try again next second.
      }
    }

    try {
      double level = 0;
      for (final sender in _audioSenders.values) {
        for (final report in await sender.getStats()) {
          if (report.type == 'outbound-rtp') {
            final value = double.tryParse(
              report.values['audioLevel']?.toString() ?? '',
            );
            if (value != null && value > level) level = value;
          }
        }
      }
      final speaking =
          _micLive && !_callLeft && !_micSilenced && level > speakingAudioLevel;
      if (_selfSpeaking != speaking) {
        _selfSpeaking = speaking;
        _emit({'type': 'self_speaking', 'speaking': speaking});
      }
      } catch (_) {
        // Older native stats have no audioLevel; self speaking stays false.
      }
  }

  /// Reads the live WebRTC stats for one peer: the candidate-pair carries
  /// round-trip time and available outgoing bitrate, the inbound-rtp report
  /// carries the lost/received packet counts. Missing numbers are left null.
  Future<PeerLinkStats?> _readLinkStats(RTCPeerConnection pc) async {
    double? roundTripMs;
    double? availableBitrate;
    double? packetsLost;
    double? packetsReceived;
    for (final report in await pc.getStats()) {
      if (report.type == 'candidate-pair') {
        // currentRoundTripTime is in seconds.
        final roundTripTime = double.tryParse(
          report.values['currentRoundTripTime']?.toString() ?? '',
        );
        if (roundTripTime != null) roundTripMs = roundTripTime * 1000;
        final bitrate = double.tryParse(
          report.values['availableOutgoingBitrate']?.toString() ?? '',
        );
        if (bitrate != null) availableBitrate = bitrate;
      } else if (report.type == 'inbound-rtp') {
        final lost = double.tryParse(
          report.values['packetsLost']?.toString() ?? '',
        );
        if (lost != null) packetsLost = (packetsLost ?? 0) + lost;
        final received = double.tryParse(
          report.values['packetsReceived']?.toString() ?? '',
        );
        if (received != null) packetsReceived = (packetsReceived ?? 0) + received;
      }
    }
    double? lostFraction;
    if (packetsLost != null && packetsReceived != null) {
      final total = packetsLost + packetsReceived;
      if (total > 0) lostFraction = packetsLost / total;
    }
    if (roundTripMs == null && availableBitrate == null && lostFraction == null) {
      return null;
    }
    return PeerLinkStats(
      roundTripMs: roundTripMs,
      lostFraction: lostFraction,
      availableBitrateBps: availableBitrate,
    );
  }

  /// Pushes one peer's latest link numbers through the evaluator and, when the
  /// word changes, stores it in the peer state and emits a peer_quality event
  /// beside peer_speaking.
  Future<void> _updateQuality(String peerId, RTCPeerConnection? pc) async {
    PeerLinkStats? stats;
    if (_testStats != null) {
      stats = _testStats![peerId];
    } else if (pc != null) {
      stats = await _readLinkStats(pc);
    }
    if (stats == null) return; // nothing measured yet: the word stays unknown
    final evaluator =
        _qualityEvaluators.putIfAbsent(peerId, NetworkQualityEvaluator.new);
    final previous = _state(peerId).network;
    final quality = evaluator.update(stats);
    if (quality != previous) {
      _setPeerState(peerId, _state(peerId).copyWith(network: quality));
      _emit({
        'type': 'peer_quality',
        'peerId': peerId,
        'quality': quality.name,
      });
    }
  }

  @override
  Future<void> leaveCall() async {
    if (_callLeft) return;
    _callLeft = true;
    for (final sender in [..._audioSenders.values, ..._videoSenders.values]) {
      try {
        await sender.replaceTrack(null);
      } catch (_) {}
    }
    for (final track in _localStream?.getTracks() ?? const <MediaStreamTrack>[]) {
      await track.stop();
    }
    _audioTrack = null;
    _videoTrack = null;
    _micLive = false;
    await _updateSelfRenderer();
    _emit({'type': 'call_left', 'left': true});
    await _announceCallState();
  }

  Future<void> removePeer(String peerId) async {
    final channel = _gameChannels.remove(peerId);
    await channel?.close();
    final pc = _peers.remove(peerId);
    await pc?.close();
    _pendingCandidates.remove(peerId);
    _audioSenders.remove(peerId);
    _videoSenders.remove(peerId);
    _remoteAudioTracks.remove(peerId);
    _remoteVideoTracks.remove(peerId);
    _remoteStreams.remove(peerId);
    await _videoRenderers.remove(peerId)?.dispose();
    _callStates.remove(peerId);
    _emit({'type': 'peer_removed', 'peerId': peerId});
  }

  void _emit(Map<String, dynamic> event) {
    if (!_events.isClosed) _events.add(event);
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _speakingTimer?.cancel();
    await _signalSubscription?.cancel();
    for (final id in _peers.keys.toList()) {
      await removePeer(id);
    }
    for (final track in _localStream?.getTracks() ?? const <MediaStreamTrack>[]) {
      await track.stop();
    }
    await _localStream?.dispose();
    await _selfRenderer?.dispose();
    await _gameMessages.close();
    await _events.close();
  }
}
