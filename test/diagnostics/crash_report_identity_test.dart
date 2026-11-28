import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:scum_with_friends/diagnostics/crash_report.dart';

/// A distinctly named marker error class: the report must keep the class
/// name and the sentence around the user's own identity display name while
/// the name itself is redacted.
class IdentityMarkerError extends StateError {
  IdentityMarkerError()
    : super('identity panel reloaded for Luchyo Adams '
          'while the friends list rebuilt');

  @override
  String toString() => 'IdentityMarkerError: $message';
}

void main() {
  late Directory temp;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('scum_crash_identity');
  });
  tearDown(() async {
    if (temp.existsSync()) {
      await temp.delete(recursive: true);
    }
  });

  test(
    'the install\'s own identity display name, registered once through '
    'CrashReporter.registerSensitive, is redacted from every report and '
    'belongs to that reporter instance only',
    () async {
      const ownName = 'Luchyo Adams';

      final reporter = CrashReporter(
        reportPath: () async => '${temp.path}/crash_report.txt',
      );
      CrashReporter.instance = reporter;
      try {
        CrashReporter.registerSensitive([ownName]);

        final error = IdentityMarkerError();
        final report = reporter.formatReport(error, StackTrace.current);

        // Still a useful report: the marker error class and the surrounding
        // error text survive the scrubber.
        expect(report, contains('IdentityMarkerError'));
        expect(report, contains('identity panel reloaded'));
        expect(report, contains('while the friends list rebuilt'));
        expect(report, contains('[redacted]'));

        // The install's own name never echoes back from a crash report.
        for (final marker in [ownName, 'Luchyo', 'Adams']) {
          expect(report, isNot(contains(marker)), reason: 'leaked $marker');
        }

        // Registration is per-instance, not global: a second reporter that
        // never registered the name carries it through untouched.
        final second = CrashReporter();
        final secondReport = second.formatReport(error, StackTrace.current);
        expect(secondReport, contains(ownName));

        // What is persisted to disk is exactly the scrubbed report.
        await reporter.report(error, StackTrace.current);
        final written =
            await File('${temp.path}/crash_report.txt').readAsString();
        expect(written, contains('IdentityMarkerError'));
        for (final marker in [ownName, 'Luchyo', 'Adams']) {
          expect(written, isNot(contains(marker)), reason: 'disk leaked $marker');
        }
      } finally {
        CrashReporter.instance = null;
      }
    },
  );
}
