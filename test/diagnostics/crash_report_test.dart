import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:scum_with_friends/diagnostics/crash_report.dart';
import 'package:scum_with_friends/online/friends.dart';
import 'package:scum_with_friends/scum/scum.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  late Directory temp;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('scum_crash');
  });
  tearDown(() async {
    if (temp.existsSync()) {
      await temp.delete(recursive: true);
    }
  });

  test(
    'a report keeps the error type but drops seat names, peer ids, cards, '
    'scores and audio from both the message and the stack',
    () async {
      const seatName = 'Zaphod Beeblebrox';
      const peerFragment = 'b3f9c0ffee1e2a4f'; // a peer id / pubkey fragment
      const audioPath = 'assets/audio/sauerkraut_mad_1.mp3';

      final reporter = CrashReporter(
        sensitive: const [seatName],
        reportPath: () async => '${temp.path}/crash_report.txt',
      );

      final error = StateError(
        "deal failed for seat '$seatName' holding AS KS Ace of Spades, "
        'scores [127, 3, 0, 4], peer $peerFragment audio $audioPath',
      );
      final stack = StackTrace.fromString(
        '#0 ScumRound.deal (package:scum_with_friends/scum/scum.dart:228:12)\n'
        '#1 _LocalScumPageState._initialMatch for $seatName holding AS, '
        'scores [127, 3, 0, 4], peer $peerFragment\n',
      );

      final report = reporter.formatReport(error, stack);

      // The framework error type survives so the report is still useful.
      expect(report, contains('StateError'));

      // None of the planted secrets survive the scrubber.
      for (final marker in [
        seatName,
        'Zaphod',
        'Beeblebrox',
        peerFragment,
        'AS',
        'KS',
        'Ace of Spades',
        '127',
        audioPath,
        'sauerkraut',
      ]) {
        expect(report, isNot(contains(marker)), reason: 'leaked $marker');
      }

      // The scrubber is reachable on its own and the same for a bare string.
      final scrubbed = reporter.scrub(
        "$seatName scores [127, 3, 0, 4] $peerFragment $audioPath AS",
      );
      expect(scrubbed, isNot(contains('Zaphod')));
      expect(scrubbed, isNot(contains('127')));

      // What is persisted to disk is exactly the scrubbed report.
      await reporter.report(error, stack);
      final written =
          await File('${temp.path}/crash_report.txt').readAsString();
      expect(written, contains('StateError'));
      for (final marker in [
        seatName,
        peerFragment,
        '127',
        audioPath,
      ]) {
        expect(written, isNot(contains(marker)), reason: 'disk leaked $marker');
      }
    },
  );

  test(
    'a report drops the local user\'s own seat name, the saved friend '
    'nicknames and the room/invite topic, and the clear forgets them',
    () async {
      // f283: the user's own data is as private as an opponent's.
      SharedPreferences.setMockInitialValues({});
      final store = FriendsStore(await SharedPreferences.getInstance());
      await store.recordMatch(pubkey: 'a' * 64, name: 'Ginger Nitware');
      await store.recordMatch(pubkey: 'b' * 64, name: 'Proflit Fustion');

      const ownSeat = 'Luchyo Adams';
      const roomTopic = 'K9FQVX';

      final reporter = CrashReporter(
        reportPath: () async => '${temp.path}/crash_report.txt',
      );
      CrashReporter.instance = reporter;
      try {
        final registered = CrashReporter.registerOwnSensitive(
          friends: store,
          ownSeatName: ownSeat,
          roomTopic: roomTopic,
        );
        expect(
          registered,
          containsAll(<String>{
            'Ginger Nitware',
            'Proflit Fustion',
            ownSeat,
            roomTopic,
          }),
        );

        final error = StateError(
          "reseat failed: friend 'Ginger Nitware' would not join seat "
          "'Luchyo Adams' in room K9FQVX while Proflit Fustion watched",
        );
        final report = reporter.formatReport(error, StackTrace.current);

        // Still a useful report: the framework error type survives.
        expect(report, contains('StateError'));
        expect(report, contains('[redacted]'));

        // Not one substring of the user's own data survives.
        for (final marker in [
          'Ginger Nitware',
          'Ginger',
          'Nitware',
          'Proflit Fustion',
          'Proflit',
          'Fustion',
          ownSeat,
          'Luchyo',
          'Adams',
          roomTopic,
        ]) {
          expect(report, isNot(contains(marker)), reason: 'leaked $marker');
        }

        // The lifecycle: clear forgets exactly what was registered.
        CrashReporter.clearSensitive(registered);
        for (final marker in [
          'Ginger Nitware',
          'Proflit Fustion',
          ownSeat,
          roomTopic,
        ]) {
          expect(reporter.sensitiveKeys, isNot(contains(marker)),
              reason: 'held $marker');
        }
      } finally {
        CrashReporter.instance = null;
      }
    },
  );

  test('a bare ScumMatch-derived string is fully excluded', () {
    final reporter = CrashReporter();
    final match = ScumMatch(ScumRuleSet(), Random(7));

    final serialized = jsonEncode(match.toJson());
    // Sanity: the raw match really does carry hands, scores and seats.
    expect(serialized, contains('"scores"'));
    expect(serialized, contains('"initialScores"'));

    final scrubbed = reporter.scrub(serialized);

    // Nothing from the game state is kept: not a single digit, not a card.
    expect(scrubbed, isNot(contains(RegExp(r'[0-9]'))));
    expect(scrubbed, isNot(contains('♠')));
    expect(scrubbed, isNot(contains('"hand"')));
    expect(scrubbed, isNot(contains('"scores"')));
    expect(scrubbed, equals('[game-state-redacted]'));
  });
}
