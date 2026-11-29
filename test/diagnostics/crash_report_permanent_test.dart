import 'package:flutter_test/flutter_test.dart';
import 'package:scum_with_friends/diagnostics/crash_report.dart';

/// A distinctly named marker error class whose message carries both the
/// process-lifetime friend nickname and the per-session opponent name: the
/// report must keep the class name and the sentence around them while the
/// names themselves are handled according to their registration lifetime.
class PermanentMarkerError extends StateError {
  PermanentMarkerError()
    : super('lobby disposed while Alice Bestpal Neighbour watched '
          'Opponent Rook Recounted');

  @override
  String toString() => 'PermanentMarkerError: $message';
}

void main() {
  setUp(() {
    CrashReporter.instance = null;
  });
  tearDown(() {
    CrashReporter.instance = null;
  });

  test(
    'a permanently registered friend nickname survives the lobby dispose '
    'clearSensitive of its own-session set, while the per-session opponent '
    'name is forgotten (and a second reporter still carries both)',
    () {
      const permanentFriend = 'Alice Bestpal Neighbour';
      const sessionOpponent = 'Opponent Rook Recounted';

      final reporter = CrashReporter();
      CrashReporter.instance = reporter;

      // main() registers the saved friend nickname once for the whole process
      // lifetime (f291), marked permanent so no clearSensitive may drop it.
      CrashReporter.registerSensitive([permanentFriend], permanent: true);
      // The lobby registers the opponent name per-session (f279), never
      // marked permanent, so its own dispose can forget it.
      CrashReporter.registerSensitive([sessionOpponent]);

      // Before the lobby closes, both names are redacted.
      final error = PermanentMarkerError();
      final before = reporter.formatReport(error, StackTrace.current);
      expect(before, contains('PermanentMarkerError'));
      expect(before, contains('lobby disposed while'));
      expect(before, contains('[redacted]'));
      for (final token in [...permanentFriend.split(' '),
                           ...sessionOpponent.split(' ')]) {
        expect(before, isNot(contains(token)), reason: 'leaked $token');
      }

      // The lobby disposes: it hands back its own-session set, which overlaps
      // the process-lifetime names (the friends store fed it the same friend
      // nickname), alongside the opponent name.
      CrashReporter.clearSensitive({permanentFriend, sessionOpponent});

      // The permanent friend nickname is STILL redacted in a later report.
      final after = reporter.formatReport(error, StackTrace.current);
      expect(after, contains('PermanentMarkerError'));
      for (final token in permanentFriend.split(' ')) {
        expect(after, isNot(contains(token)),
            reason: 'permanent friend leaked $token');
      }

      // The non-permanent opponent name is now carried again: it was cleared.
      expect(after, contains(sessionOpponent));

      // The clear left exactly the permanent key behind in the exclusion set.
      expect(reporter.sensitiveKeys, contains(permanentFriend));
      expect(reporter.sensitiveKeys, isNot(contains(sessionOpponent)));

      // Registration is per-instance, not global: a second reporter that never
      // registered either name still carries both through untouched.
      final second = CrashReporter();
      final secondReport = second.formatReport(error, StackTrace.current);
      expect(secondReport, contains(permanentFriend));
      expect(secondReport, contains(sessionOpponent));
    },
  );
}
