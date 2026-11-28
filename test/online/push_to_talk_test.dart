import 'package:dart_nostr/dart_nostr.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:scum_with_friends/online/identity.dart';
import 'package:scum_with_friends/online/online_call.dart';
import 'package:scum_with_friends/online/online_lobby.dart';
import 'package:scum_with_friends/online/peer_mesh.dart';
import 'package:scum_with_friends/online/scum_network.dart';
import 'package:scum_with_friends/online/signaling_client.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// A stand-in microphone track: PeerMesh drives the mute and push-to-talk
/// paths against this, and its `enabled` flag is the answer - the mic is
/// live exactly while it is enabled. No WebRTC device involved.
class FakeTrack extends MediaStreamTrack {
  @override
  final String id = 'fake-mic-1';
  @override
  String label = 'Fake microphone';
  @override
  final String kind = 'audio';

  bool _enabled = true;

  @override
  bool get enabled => _enabled;

  @override
  set enabled(bool value) => _enabled = value;

  @override
  bool? muted = false;

  @override
  Future<void> stop() async {}

  @override
  Future<void> dispose() async {}
}

/// A real PeerMesh, built without ever dialing a relay or capturing a
/// device: the constructor connects nothing.
PeerMesh _mesh() {
  final identity = ScumIdentity(
    keys: NostrKeyPairs.generate(),
    displayName: 'Me',
  );
  final room = RoomReady(
    roomCode: 'ABC123',
    selfId: identity.pubkey,
    hostId: identity.pubkey,
    isHost: true,
    locked: false,
    peers: const [],
    iceServers: const [],
  );
  return PeerMesh(signaling: SignalingClient(identity: identity), room: room);
}

/// A fake OnlineCall for the table chrome, with push-to-talk support.
class PttCall implements OnlineCall {
  final Map<String, PeerCallState> states = {};
  bool micLive = true;
  bool micMuted = false;
  bool cameraAvailable = false;
  bool cameraEnabled = false;
  bool selfSpeaking = false;
  bool callLeft = false;
  bool pushToTalk = false;
  bool talkHeld = false;

  PttCall({List<String>? peers}) {
    for (final peerId in peers ?? const <String>[]) {
      states[peerId] = const PeerCallState();
    }
  }

  @override
  Stream<Map<String, dynamic>> get callEvents =>
      const Stream<Map<String, dynamic>>.empty();

  @override
  List<String> get peers => states.keys.toList();

  @override
  PeerCallState stateFor(String peerId) =>
      states.putIfAbsent(peerId, () => const PeerCallState());

  @override
  RTCVideoRenderer? videoRendererFor(String peerId) => null;

  @override
  RTCVideoRenderer? get selfRenderer => null;

  @override
  Future<void> setMuted(bool muted) async => micMuted = muted;

  @override
  Future<void> setPushToTalk(bool enabled) async {
    pushToTalk = enabled;
    if (enabled) micMuted = true;
    if (!enabled) talkHeld = false;
  }

  @override
  Future<void> setTalkHeld(bool held) async =>
      talkHeld = pushToTalk ? held : false;

  @override
  Future<void> setCameraEnabled(bool enabled) async => cameraEnabled = enabled;

  @override
  Future<void> rejoinCall() async {}

  @override
  Future<void> switchCamera() async {}

  @override
  Future<void> setPeerMutedForYou(String peerId, bool muted) async {}

  @override
  Future<void> setPeerVideoHiddenForYou(String peerId, bool hidden) async {}

  @override
  Future<void> setPeerVolume(String peerId, double volume) async {}

  @override
  Future<List<CallInputDevice>> listDevices() async => const [];

  @override
  Future<bool> selectDevice(CallInputDevice device) async => false;

  @override
  Future<void> setSpeakerphone(bool on) async {}

  @override
  Future<void> leaveCall() async => callLeft = true;
}

OnlineScumView _view() => OnlineScumView.fromJson({
  'localSeat': 0,
  'seats': [
    {'seat': 0, 'name': 'Me', 'peerId': 'p0', 'isCat': false, 'catImageIndex': 0},
    {'seat': 1, 'name': 'Jo', 'peerId': 'p1', 'isCat': false, 'catImageIndex': 1},
    {'seat': 2, 'name': 'Mochi', 'peerId': null, 'isCat': true, 'catImageIndex': 2},
    {'seat': 3, 'name': 'Pixel', 'peerId': null, 'isCat': true, 'catImageIndex': 3},
  ],
  'scores': [0, 0, 0, 0],
  'roundsCompleted': 0,
  'totalRounds': 8,
  'firstRound': true,
  'roundStatus': 'playing',
  'roundOver': false,
  'matchOver': false,
  'currentPlayer': 0,
  'handCounts': [1, 1, 1, 1],
  'finishPositions': [null, null, null, null],
  'hand': '',
  'receivedCards': '',
  'role': 'Citizen',
  'roleNames': ['Citizen', 'Citizen', 'Citizen', 'Citizen'],
  'tradeCardsRequired': 0,
  'legalPlays': [],
  'canPass': false,
  'trickActions': [],
  'winningSeats': [],
});

Future<void> _pumpTable(WidgetTester tester, OnlineCall call) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: OnlineGameBody(
          view: _view(),
          roomCode: 'ABC123',
          gameError: null,
          onCommand: (_) async {},
          call: call,
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  test('option on: mic muted at call start, live only while held', () async {
    final mesh = _mesh();
    addTearDown(mesh.close);
    final events = <Map<String, dynamic>>[];
    final sub = mesh.events.listen(events.add);
    final track = FakeTrack();
    mesh.setAudioTrackForTest(track);

    expect(mesh.micLive, isTrue);
    expect(track.enabled, isTrue); // open microphone by default, as today

    // The lobby applies the persisted option before the call starts.
    await mesh.setPushToTalk(true);
    expect(mesh.pushToTalk, isTrue);
    expect(mesh.micMuted, isTrue); // muted by default
    expect(track.enabled, isFalse); // and actually not transmitting
    expect(
      events.any(
        (e) => e['type'] == 'ptt_changed' && e['pushToTalk'] == true,
      ),
      isTrue,
    ); // ptt_changed rides alongside mute_changed

    // Hold the Talk button: the microphone is live for exactly the hold.
    await mesh.setTalkHeld(true);
    expect(mesh.talkHeld, isTrue);
    expect(track.enabled, isTrue);

    // Release: muted again.
    await mesh.setTalkHeld(false);
    expect(mesh.talkHeld, isFalse);
    expect(track.enabled, isFalse);

    await sub.cancel();
  });

  test('the hold wins over the user mute; releasing re-mutes', () async {
    final mesh = _mesh();
    addTearDown(mesh.close);
    final track = FakeTrack();
    mesh.setAudioTrackForTest(track);

    await mesh.setPushToTalk(true);
    await mesh.setMuted(true); // the user's own mute (already on)
    expect(track.enabled, isFalse);

    await mesh.setTalkHeld(true);
    expect(track.enabled, isTrue); // held beats muted

    await mesh.setMuted(false); // still held: the hold carries the mic
    expect(track.enabled, isTrue);

    await mesh.setTalkHeld(false);
    expect(track.enabled, isFalse); // releasing re-mutes
  });

  test('option off: today\'s mute semantics are unchanged', () async {
    final mesh = _mesh();
    addTearDown(mesh.close);
    final events = <Map<String, dynamic>>[];
    final sub = mesh.events.listen(events.add);
    final track = FakeTrack();
    mesh.setAudioTrackForTest(track);

    expect(mesh.pushToTalk, isFalse);
    expect(mesh.micMuted, isFalse);
    expect(track.enabled, isTrue);

    await mesh.setMuted(true);
    expect(mesh.micMuted, isTrue);
    expect(track.enabled, isFalse);
    expect(
      events.any((e) => e['type'] == 'mute_changed' && e['muted'] == true),
      isTrue,
    );

    await mesh.setMuted(false);
    expect(track.enabled, isTrue);

    mesh.toggleMuted();
    expect(mesh.micMuted, isTrue);
    expect(track.enabled, isFalse);

    // Holding Talk with the option off changes nothing.
    await mesh.setTalkHeld(true);
    expect(mesh.talkHeld, isFalse);
    expect(track.enabled, isFalse);
    await mesh.setMuted(false);
    expect(track.enabled, isTrue);

    // Turning the option on and back off mid-call: the mic returns to
    // whatever the user's mute says.
    await mesh.setPushToTalk(true);
    expect(track.enabled, isFalse);
    await mesh.setPushToTalk(false);
    expect(mesh.talkHeld, isFalse);
    await mesh.setMuted(false);
    expect(track.enabled, isTrue);

    await sub.cancel();
  });

  testWidgets('the table shows the Talk button and a words-labelled toggle',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final call = PttCall(peers: ['p1']);
    await _pumpTable(tester, call);

    // Option off: no Talk button, and the toggle says so in words.
    expect(find.byKey(const Key('talk_button')), findsNothing);
    expect(find.text('Push-to-talk: off'), findsOneWidget);

    // Turn the option on next to the mic controls.
    await tester.tap(find.byKey(const Key('self_push_to_talk')));
    await tester.pump();
    expect(call.pushToTalk, isTrue);
    expect(find.text('Push-to-talk: on'), findsOneWidget);
    expect(find.byKey(const Key('talk_button')), findsOneWidget);
    expect(find.text('mic off (push-to-talk)'), findsOneWidget);

    // Press and hold: the state says so in words, not colour alone.
    final gesture = await tester.startGesture(
      tester.getCenter(find.byKey(const Key('talk_button'))),
    );
    await tester.pump();
    expect(call.talkHeld, isTrue);
    expect(find.text('holding to talk'), findsOneWidget);

    // Release.
    await gesture.up();
    await tester.pump();
    expect(call.talkHeld, isFalse);
    expect(find.text('mic off (push-to-talk)'), findsOneWidget);

    // The option is persisted with the other call defaults, like the
    // remembered devices.
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool(kPrefPushToTalk), isTrue);

    // The next call applies the stored pref (as the lobby connect does):
    // the microphone is muted from the start of the call.
    final mesh = _mesh();
    addTearDown(mesh.close);
    final track = FakeTrack();
    mesh.setAudioTrackForTest(track);
    await mesh.setPushToTalk(prefs.getBool(kPrefPushToTalk) == true);
    expect(mesh.micMuted, isTrue);
    expect(track.enabled, isFalse);
    expect(prefs.getBool(kPrefPushToTalk), isTrue);
  });
}
