import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:scum_with_friends/diagnostics/crash_report.dart';
import 'package:scum_with_friends/online/online_lobby.dart';
import 'package:scum_with_friends/online/signaling_client.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// f279: the online lobby registers the opponent seat names it knows with
/// the crash reporter while the room is open, and forgets them when the room
/// closes, so a live online crash can never carry an opponent's name.
/// Headless: no network, no voice (testWidgets runs in fake-async, so no
/// real file I/O here - the on-disk case is crash_report_test.dart).
String pk(String seed) => seed * 64;

void main() {
  const seatName = 'Zaphod Beeblebrox';
  const opponentA = 'Wiggleworth Fothergill';
  const opponentB = 'Fiddlebrook Tallowburn';

  late CrashReporter reporter;

  setUp(() {
    reporter = CrashReporter();
    CrashReporter.instance = reporter;
  });

  tearDown(() {
    CrashReporter.instance = null;
  });

  testWidgets(
    'a live online crash never carries an opponent seat name, and the room '
    'close forgets the registered names',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      await tester.pumpWidget(const MaterialApp(home: OnlineLobbyPage.join()));

      final dynamic lobby = tester.state<State<OnlineLobbyPage>>(
        find.byType(OnlineLobbyPage),
      );

      // Open the room: this install plus two opponents.
      final peers = [
        SignalingPeer(id: pk('m'), name: seatName, isHost: true),
        SignalingPeer(id: pk('a'), name: opponentA, isHost: false),
        SignalingPeer(id: pk('b'), name: opponentB, isHost: false),
      ];
      lobby.room = RoomReady(
        roomCode: 'ABCDEF',
        selfId: pk('m'),
        hostId: pk('m'),
        isHost: true,
        locked: false,
        peers: peers,
        iceServers: const [],
      );
      lobby.peers = List<SignalingPeer>.of(peers);
      lobby.registerOpponentSeatNames();

      // The lobby's wiring reached the reporter: both opponent names are
      // registered, our own seat name is not.
      expect(reporter.sensitiveKeys, contains(opponentA));
      expect(reporter.sensitiveKeys, contains(opponentB));
      expect(reporter.sensitiveKeys, isNot(contains(seatName)));

      // A crash while the room is live names both opponents: neither may
      // survive into the report.
      final error = StateError(
        'seat $opponentA refused to pass the round to $opponentB',
      );
      final report = reporter.formatReport(error, StackTrace.current);
      expect(report, contains('StateError'));
      expect(report, contains('[redacted]'));
      expect(report, isNot(contains(opponentA)), reason: 'leaked $opponentA');
      expect(report, isNot(contains(opponentB)), reason: 'leaked $opponentB');

      // Close the room: the lobby unmounts, and dispose() forgets the names.
      await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
      await tester.pump();

      // No opponent name is held past the room.
      expect(reporter.sensitiveKeys, isNot(contains(opponentA)));
      expect(reporter.sensitiveKeys, isNot(contains(opponentB)));

      // A later crash, with no re-registration, still produces a clean
      // report: the pattern scrubbers keep working after the room closed.
      final lateError = StateError(
        "stale match ended scores [127, 3, 0, 4] for peer b3f9c0ffee1e2a4f "
        'at assets/audio/sauerkraut_mad_1.mp3',
      );
      final lateReport = reporter.formatReport(lateError, null);
      expect(lateReport, isNot(contains('127')));
      expect(lateReport, isNot(contains('b3f9c0ffee1e2a4f')));
      expect(lateReport, isNot(contains('sauerkraut')));
      expect(lateReport, isNot(contains(opponentA)));
      expect(lateReport, isNot(contains(opponentB)));
    },
  );
}
