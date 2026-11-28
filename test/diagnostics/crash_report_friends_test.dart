import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:scum_with_friends/diagnostics/crash_report.dart';
import 'package:scum_with_friends/online/friends.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// A distinctly named marker error class: the report must keep the class
/// name and the sentence around the saved friend nicknames while the
/// nicknames themselves are redacted.
class FriendsMarkerError extends StateError {
  FriendsMarkerError()
    : super('friends sheet rebuilt for Alice InWonderland and '
          'Bob TheBuilder while the match list refreshed');

  @override
  String toString() => 'FriendsMarkerError: $message';
}

void main() {
  late Directory temp;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('scum_crash_friends');
  });
  tearDown(() async {
    CrashReporter.instance = null;
    if (temp.existsSync()) {
      await temp.delete(recursive: true);
    }
  });

  test(
    'saved friend nicknames seeded through a FriendsStore, registered once '
    'through CrashReporter.registerSensitive, are redacted from every report '
    'and belong to that reporter instance only',
    () async {
      const friendNames = ['Alice InWonderland', 'Bob TheBuilder'];

      // Seed the store exactly as the app persists it, then load it the way
      // main() does and register the names like f288 did for the identity.
      SharedPreferences.setMockInitialValues({
        FriendsStore.friendsKey: jsonEncode([
          {
            'pubkey': 'pub-alice',
            'name': friendNames[0],
            'lastPlayedAt': '2026-11-01T00:00:00.000',
          },
          {
            'pubkey': 'pub-bob',
            'name': friendNames[1],
            'lastPlayedAt': '2026-11-02T00:00:00.000',
          },
        ]),
      });
      final store = await FriendsStore.open();
      final registered = store.friends
          .map((friend) => friend.name)
          .where((name) => name.trim().isNotEmpty)
          .toList();
      expect(registered, hasLength(2));

      final reporter = CrashReporter(
        reportPath: () async => '${temp.path}/crash_report.txt',
      );
      CrashReporter.instance = reporter;
      CrashReporter.registerSensitive(registered);

      final error = FriendsMarkerError();
      final report = reporter.formatReport(error, StackTrace.current);

      // Still a useful report: the marker error class and the surrounding
      // error text survive the scrubber.
      expect(report, contains('FriendsMarkerError'));
      expect(report, contains('friends sheet rebuilt'));
      expect(report, contains('while the match list refreshed'));
      expect(report, contains('[redacted]'));

      // A friend's saved nickname never echoes back from a crash report.
      for (final name in friendNames) {
        for (final token in name.split(' ')) {
          expect(report, isNot(contains(token)), reason: 'leaked $token');
        }
      }

      // Registration is per-instance, not global: a second reporter that
      // never registered the names carries them through untouched.
      final second = CrashReporter();
      final secondReport = second.formatReport(error, StackTrace.current);
      for (final name in friendNames) {
        expect(secondReport, contains(name));
      }

      // What is persisted to disk is exactly the scrubbed report.
      await reporter.report(error, StackTrace.current);
      final written = await File('${temp.path}/crash_report.txt')
          .readAsString();
      expect(written, contains('FriendsMarkerError'));
      for (final name in friendNames) {
        for (final token in name.split(' ')) {
          expect(written, isNot(contains(token)),
              reason: 'disk leaked $token');
        }
      }
    },
  );
}
