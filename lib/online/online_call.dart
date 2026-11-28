import 'dart:async';

import 'package:flutter_webrtc/flutter_webrtc.dart';

/// The words shown for one peer's link. Hysteresis (see
/// `lib/online/network_quality.dart`) keeps these stable: a flaky or
/// still-measuring link is never shown as `good`.
enum NetworkQuality { unknown, poor, fair, good }

/// What a seat knows about one human opponent's part of the call.
class PeerCallState {
  /// Their microphone is on (announced over the call state channel).
  final bool micOn;

  /// Their camera is sending video.
  final bool cameraOn;

  /// Their voice is currently audible (voice activity).
  final bool speaking;

  /// This device silenced them locally; nobody else is affected.
  final bool mutedForYou;

  /// This device hides their video locally; nobody else is affected.
  final bool videoHiddenForYou;

  /// Local playback volume for them, 0..1.
  final double volume;

  /// Words for their link quality (unknown until measured; see NetworkQuality).
  final NetworkQuality network;

  const PeerCallState({
    this.micOn = true,
    this.cameraOn = false,
    this.speaking = false,
    this.mutedForYou = false,
    this.videoHiddenForYou = false,
    this.volume = 1.0,
    this.network = NetworkQuality.unknown,
  });

  PeerCallState copyWith({
    bool? micOn,
    bool? cameraOn,
    bool? speaking,
    bool? mutedForYou,
    bool? videoHiddenForYou,
    double? volume,
    NetworkQuality? network,
  }) {
    return PeerCallState(
      micOn: micOn ?? this.micOn,
      cameraOn: cameraOn ?? this.cameraOn,
      speaking: speaking ?? this.speaking,
      mutedForYou: mutedForYou ?? this.mutedForYou,
      videoHiddenForYou: videoHiddenForYou ?? this.videoHiddenForYou,
      volume: volume ?? this.volume,
      network: network ?? this.network,
    );
  }
}

/// One selectable input/output device (mic, camera, speaker).
class CallInputDevice {
  static const audioInput = 'audioinput';
  static const videoInput = 'videoinput';
  static const audioOutput = 'audiooutput';

  final String kind;
  final String deviceId;
  final String label;

  const CallInputDevice({
    required this.kind,
    required this.deviceId,
    required this.label,
  });

  @override
  bool operator ==(Object other) =>
      other is CallInputDevice &&
      other.kind == kind &&
      other.deviceId == deviceId;

  @override
  int get hashCode => Object.hash(kind, deviceId);
}

/// The voice+video call that runs alongside an online room.
///
/// `PeerMesh` implements this over the WebRTC mesh; tests use a fake so the
/// table controls can be driven without any network or camera.
abstract class OnlineCall {
  /// Call lifecycle and per-peer changes (see docs/PROTOCOL.md).
  Stream<Map<String, dynamic>> get callEvents;

  /// Human peers currently in the call.
  List<String> get peers;

  PeerCallState stateFor(String peerId);

  /// The opponent's live video renderer, or null when they have no camera,
  /// their camera is off, or this device hid their video.
  RTCVideoRenderer? videoRendererFor(String peerId);

  /// This device's own preview renderer, or null with no usable camera.
  RTCVideoRenderer? get selfRenderer;

  bool get micLive;
  bool get micMuted;
  bool get cameraAvailable;
  bool get cameraEnabled;
  bool get selfSpeaking;
  bool get callLeft;

  /// Push-to-talk option: when on, the microphone is muted by default and
  /// live only while [setTalkHeld] says it is held.
  bool get pushToTalk;

  /// True while the Talk button is currently held down.
  bool get talkHeld;

  Future<void> setMuted(bool muted);

  /// Turn push-to-talk on or off. With it on the mic is muted by default;
  /// with it off the mute button behaves exactly as before.
  Future<void> setPushToTalk(bool enabled);

  /// Hold (true) or release (false) the Talk button. Only meaningful while
  /// push-to-talk is on: the hold wins over the user's own mute during the
  /// hold, and releasing re-mutes.
  Future<void> setTalkHeld(bool held);

  Future<void> setCameraEnabled(bool enabled);

  /// Restart capture after leaveCall (or a denied permission retry).
  Future<void> rejoinCall();

  /// Front/back camera on phones.
  Future<void> switchCamera();

  Future<void> setPeerMutedForYou(String peerId, bool muted);
  Future<void> setPeerVideoHiddenForYou(String peerId, bool hidden);
  Future<void> setPeerVolume(String peerId, double volume);

  Future<List<CallInputDevice>> listDevices();

  /// Returns false when the platform cannot switch this kind of device.
  Future<bool> selectDevice(CallInputDevice device);

  Future<void> setSpeakerphone(bool on);

  Future<void> leaveCall();
}
