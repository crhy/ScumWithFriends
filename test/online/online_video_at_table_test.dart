import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:scum_with_friends/online/online_call.dart';
import 'package:scum_with_friends/online/online_lobby.dart';
import 'package:scum_with_friends/online/scum_network.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// A stand-in for PeerMesh so the table's video-call controls can be tested
/// without network, camera, or WebRTC.
class FakeOnlineCall implements OnlineCall {
  final _events = StreamController<Map<String, dynamic>>.broadcast();
  final Map<String, PeerCallState> states = {};
  final Map<String, RTCVideoRenderer> renderers = {};
  final List<CallInputDevice> devices;
  final List<String> dialed = [];

  @override
  RTCVideoRenderer? selfRenderer;
  bool micLive = true;
  bool micMuted = false;
  bool cameraAvailable = true;
  bool cameraEnabled = true;
  bool selfSpeaking = false;
  bool callLeft = false;

  FakeOnlineCall({
    List<String>? peers,
    List<CallInputDevice>? devices,
  }) : devices = devices ?? const [] {
    for (final peerId in peers ?? const <String>[]) {
      states[peerId] = const PeerCallState();
    }
  }

  @override
  Stream<Map<String, dynamic>> get callEvents => _events.stream;

  @override
  List<String> get peers => states.keys.toList();

  @override
  PeerCallState stateFor(String peerId) =>
      states.putIfAbsent(peerId, () => const PeerCallState());

  void changePeer(String peerId, PeerCallState state) {
    states[peerId] = state;
    _events.add({'type': 'peer_state', 'peerId': peerId});
  }

  @override
  RTCVideoRenderer? videoRendererFor(String peerId) {
    if (stateFor(peerId).videoHiddenForYou) return null;
    return renderers[peerId];
  }

  void _dial(String operation) {
    dialed.add(operation);
    _events.add({'type': 'call_event', 'operation': operation});
  }

  @override
  Future<void> setMuted(bool muted) async {
    micMuted = muted;
    _dial('setMuted:$muted');
  }

  bool pushToTalk = false;
  bool talkHeld = false;

  @override
  Future<void> setPushToTalk(bool enabled) async {
    pushToTalk = enabled;
    if (!enabled) talkHeld = false;
    _dial('setPushToTalk:$enabled');
  }

  @override
  Future<void> setTalkHeld(bool held) async {
    talkHeld = pushToTalk && held;
    _dial('setTalkHeld:$held');
  }

  @override
  Future<void> setCameraEnabled(bool enabled) async {
    cameraEnabled = enabled;
    _dial('setCameraEnabled:$enabled');
  }

  @override
  Future<void> rejoinCall() async => _dial('rejoinCall');

  @override
  Future<void> switchCamera() async => _dial('switchCamera');

  @override
  Future<void> setPeerMutedForYou(String peerId, bool muted) async {
    states[peerId] = stateFor(peerId).copyWith(mutedForYou: muted);
    _dial('setPeerMutedForYou:$peerId:$muted');
  }

  @override
  Future<void> setPeerVideoHiddenForYou(String peerId, bool hidden) async {
    states[peerId] =
        stateFor(peerId).copyWith(videoHiddenForYou: hidden);
    _dial('setPeerVideoHiddenForYou:$peerId:$hidden');
  }

  @override
  Future<void> setPeerVolume(String peerId, double volume) async {
    states[peerId] = stateFor(peerId).copyWith(volume: volume);
    _dial('setPeerVolume:$peerId:$volume');
  }

  @override
  Future<List<CallInputDevice>> listDevices() async => devices;

  @override
  Future<bool> selectDevice(CallInputDevice device) async {
    _dial('selectDevice:${device.deviceId}');
    return device.kind != CallInputDevice.audioOutput;
  }

  @override
  Future<void> setSpeakerphone(bool on) async => _dial('setSpeakerphone:$on');

  @override
  Future<void> leaveCall() async {
    callLeft = true;
    _dial('leaveCall');
  }

  Future<void> close() => _events.close();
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
          onLeaveTable: () {},
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets('a human seat with camera on shows live video, not an avatar',
      (tester) async {
    final call = FakeOnlineCall(peers: ['p1']);
    call.renderers['p1'] = RTCVideoRenderer();
    call.changePeer('p1', const PeerCallState(cameraOn: true));
    await _pumpTable(tester, call);

    expect(find.byKey(Key('seat_video-p1')), findsOneWidget);
    expect(find.byKey(Key('seat_avatar-Jo')), findsNothing);
    expect(find.byKey(Key('seat_micoff-p1')), findsNothing);
    await call.close();
  });

  testWidgets('a human seat with camera off shows the avatar', (tester) async {
    final call = FakeOnlineCall(peers: ['p1']);
    await _pumpTable(tester, call);

    expect(find.byKey(Key('seat_avatar-Jo')), findsOneWidget);
    expect(find.byType(RTCVideoView), findsNothing);
    await call.close();
  });

  testWidgets('a cat seat keeps the cat art', (tester) async {
    final call = FakeOnlineCall(peers: ['p1']);
    await _pumpTable(tester, call);

    expect(find.byKey(Key('seat-cat-2')), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(Key('seat-cat-2')),
        matching: find.byType(Image),
      ),
      findsOneWidget,
    );
    await call.close();
  });

  testWidgets('a muted opponent and a speaking opponent are badged',
      (tester) async {
    final call = FakeOnlineCall(peers: ['p1']);
    call.changePeer('p1', const PeerCallState(micOn: false, speaking: true));
    await _pumpTable(tester, call);

    expect(find.byKey(Key('seat_micoff-p1')), findsOneWidget);
    expect(find.byKey(Key('seat_speaking-p1')), findsOneWidget);
    await call.close();
  });

  testWidgets('self view carries mic and camera toggles that call the mesh',
      (tester) async {
    final call = FakeOnlineCall(peers: ['p1']);
    await _pumpTable(tester, call);

    expect(find.byKey(Key('self_mic')), findsOneWidget);
    expect(find.byKey(Key('self_camera')), findsOneWidget);

    await tester.tap(find.byKey(Key('self_mic')));
    await tester.pump();
    expect(call.dialed, contains('setMuted:true'));
    expect(find.byKey(Key('self_switch_camera')), findsOneWidget);

    await tester.tap(find.byKey(Key('self_camera')));
    await tester.pump();
    expect(call.dialed, contains('setCameraEnabled:false'));
    await call.close();
  });

  testWidgets('switch camera is offered while the camera runs', (tester) async {
    final call = FakeOnlineCall(peers: ['p1']);
    await _pumpTable(tester, call);

    await tester.tap(find.byKey(Key('self_switch_camera')));
    await tester.pump();
    expect(call.dialed, contains('switchCamera'));
    await call.close();
  });

  testWidgets('the quick toggle turns camera and mic off, then on',
      (tester) async {
    final call = FakeOnlineCall(peers: ['p1']);
    await _pumpTable(tester, call);

    await tester.tap(find.byKey(Key('self_quick_off')));
    await tester.pump();
    expect(call.dialed, contains('setMuted:true'));
    expect(call.dialed, contains('setCameraEnabled:false'));

    await tester.tap(find.byKey(Key('self_quick_off')));
    await tester.pump();
    expect(call.dialed, contains('setMuted:false'));
    expect(call.dialed, contains('setCameraEnabled:true'));
    await call.close();
  });

  testWidgets('leave call stops the self video and offers a return',
      (tester) async {
    final call = FakeOnlineCall(peers: ['p1']);
    call.selfRenderer = RTCVideoRenderer();
    await _pumpTable(tester, call);

    await tester.tap(find.byKey(Key('self_leave_call')));
    await tester.pump();
    expect(call.dialed, contains('leaveCall'));
    expect(call.callLeft, isTrue);

    await tester.tap(find.byKey(Key('self_leave_call')));
    await tester.pump();
    expect(call.dialed, contains('rejoinCall'));
    await call.close();
  });

  testWidgets('tapping an opponent seat can mute, hide and volume-adjust them',
      (tester) async {
    final call = FakeOnlineCall(peers: ['p1']);
    call.renderers['p1'] = RTCVideoRenderer();
    call.changePeer('p1', const PeerCallState(cameraOn: true));
    await _pumpTable(tester, call);

    await tester.tap(find.byKey(Key('seat-p1')));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(Key('peer_mute_for_you-p1')));
    await tester.pumpAndSettle();
    expect(call.stateFor('p1').mutedForYou, isTrue);
    expect(find.byKey(Key('seat_mutedforyou-p1')), findsOneWidget);

    await tester.tap(find.byKey(Key('peer_hide_video-p1')));
    await tester.pumpAndSettle();
    expect(call.stateFor('p1').videoHiddenForYou, isTrue);
    expect(
      find.descendant(
        of: find.byKey(Key('seat_video-p1')),
        matching: find.byType(RTCVideoView),
      ),
      findsNothing,
    );
    expect(find.byKey(Key('seat_avatar-Jo')), findsOneWidget);

    final slider = find.byKey(Key('peer_volume-p1'));
    expect(slider, findsOneWidget);
    await tester.drag(slider, const Offset(-200, 0));
    await tester.pumpAndSettle();
    expect(call.stateFor('p1').volume, lessThan(1.0));
    expect(call.stateFor('p1').volume, greaterThan(0.0));
    await call.close();
  });

  testWidgets('device sheet offers mic and camera picks and persists them',
      (tester) async {
    final call = FakeOnlineCall(
      peers: ['p1'],
      devices: const [
        CallInputDevice(
          kind: CallInputDevice.audioInput,
          deviceId: 'mic-1',
          label: 'Built-in mic',
        ),
        CallInputDevice(
          kind: CallInputDevice.audioInput,
          deviceId: 'mic-2',
          label: 'Headset mic',
        ),
        CallInputDevice(
          kind: CallInputDevice.videoInput,
          deviceId: 'cam-1',
          label: 'Front camera',
        ),
        CallInputDevice(
          kind: CallInputDevice.videoInput,
          deviceId: 'cam-2',
          label: 'Rear camera',
        ),
      ],
    );
    await _pumpTable(tester, call);

    await tester.tap(find.byKey(Key('self_devices')));
    await tester.pumpAndSettle();

    expect(find.byKey(Key('device_mic')), findsOneWidget);
    expect(find.byKey(Key('device_camera')), findsOneWidget);

    await tester.tap(find.byKey(Key('device_camera')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Rear camera'));
    await tester.pumpAndSettle();
    expect(call.dialed, contains('selectDevice:cam-2'));

    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('callCameraDeviceId'), 'cam-2');
    await call.close();
  });

  testWidgets('a speaking self highlights the self view', (tester) async {
    final call = FakeOnlineCall(peers: ['p1']);
    call.selfSpeaking = true;
    await _pumpTable(tester, call);

    final decorated = tester.widget<DecoratedBox>(find.byKey(Key('self_chrome')));
    final border =
        (decorated.decoration as BoxDecoration).border!.top.color;
    expect(border, Colors.green);
    await call.close();
  });
}
