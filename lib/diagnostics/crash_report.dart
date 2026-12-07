import 'dart:async';
import 'dart:io';

import '../online/friends.dart';

/// A plain-text crash report for uncaught errors that never carries room,
/// game or audio content. A stranger who is sent the written file can never
/// read an opponent's hand, seat names, peer ids, scores or captured audio:
/// only the framework error type, its message and its stack survive, with the
/// privacy-sensitive substrings removed. This is the first slice of the
/// "Crash reporting designed to exclude room/game/audio content" roadmap
/// bullet; it does not change game or voice behaviour.
class CrashReporter {
  CrashReporter({
    Iterable<String> sensitive = const [],
    this.maxReportLength = 4000,
    this.reportPath,
  }) : sensitiveKeys = _sortedLongestFirst(sensitive);

  /// The live install's reporter, set by `main`, so other code (a room that
  /// knows its seat names or peer ids) can add them to the exclusion set.
  static CrashReporter? instance;

  /// Register a privacy-sensitive literal (a seat name, a peer id, a hand as
  /// card text, an audio path) so [scrub] removes it verbatim from any report.
  /// When [permanent] is true (the default false keeps every existing call
  /// site unchanged) the literal is a process-lifetime one - this install's own
  /// identity or saved friend nicknames, registered by `main()` and never
  /// handed back - and is recorded so [clearSensitive] may never drop it.
  static void registerSensitive(Iterable<String> values,
      {bool permanent = false}) {
    final target = instance;
    if (target == null) return;
    for (final value in values) {
      if (value.isEmpty) continue;
      if (permanent) target.permanentKeys.add(value);
      if (!target.sensitiveKeys.contains(value)) {
        target.sensitiveKeys.add(value);
      }
    }
    target.sensitiveKeys.sort((a, b) => b.length.compareTo(a.length));
  }

  /// Forget previously registered literals a room no longer wants held (the
  /// opponent seat names of a room that closed): the reporter never keeps an
  /// opponent's name past the room that registered it. A literal marked
  /// [permanent] (this install's own identity/friend names, f288/f291) is
  /// never dropped, even when a lobby hands it back inside its own-session
  /// set on dispose: a crash right after a lobby closes still scrubs it.
  static void clearSensitive(Iterable<String> values) {
    final target = instance;
    if (target == null) return;
    target.sensitiveKeys.removeWhere(
      (key) => values.contains(key) && !target.permanentKeys.contains(key),
    );
  }

  /// This install's own privacy strings (f283): every saved friend nickname
  /// in [friends], the local user's own seat display name [ownSeatName] and
  /// the room/invite topic string [roomTopic]. A crash report can echo the
  /// user's own data just as easily as an opponent's, so the same scrubber
  /// must know it.
  static Set<String> ownSensitiveStrings({
    FriendsStore? friends,
    String? ownSeatName,
    String? roomTopic,
  }) =>
  {
    if (friends != null)
      for (final friend in friends.friends)
        if (friend.name.trim().isNotEmpty) friend.name,
    if (ownSeatName?.trim().isNotEmpty ?? false) ownSeatName!.trim(),
    if (roomTopic?.trim().isNotEmpty ?? false) roomTopic!.trim(),
  };

  /// Register the local user's own privacy strings through
  /// [registerSensitive] and return the exact set, so the caller can hand
  /// it to [clearSensitive] once the store/room it came from goes away.
  static Set<String> registerOwnSensitive({
    FriendsStore? friends,
    String? ownSeatName,
    String? roomTopic,
  }) {
    final values = ownSensitiveStrings(
      friends: friends,
      ownSeatName: ownSeatName,
      roomTopic: roomTopic,
    );
    registerSensitive(values);
    return values;
  }

  /// Resolves the file path the report is written to, or returns null to skip
  /// persistence. Never to the console or a network sink.
  final Future<String?> Function()? reportPath;

  final int maxReportLength;

  /// Literal substrings that must never appear in a report, longest first so
  /// overlapping names are removed whole.
  final List<String> sensitiveKeys;

  /// Keys [registerSensitive] marked permanent (this install's own identity
  /// and saved friend nicknames, registered by `main()` for the whole process
  /// lifetime): [clearSensitive] may never drop these, so a lobby's dispose of
  /// its own-session set leaves any overlapping process-lifetime name redacted.
  final Set<String> permanentKeys = {};

  static List<String> _sortedLongestFirst(Iterable<String> values) {
    final unique = <String>{...values}.toList();
    unique.sort((a, b) => b.length.compareTo(a.length));
    return unique;
  }

  /// Strip room, game and audio content from [input] before anything is kept.
  /// Drops whole game-state blobs, then registered seat names / opponent
  /// identifiers, then pattern-matched card ranks/decks, peer ids, scores and
  /// audio paths/bytes, and finally caps the length.
  String scrub(String input) {
    var s = input;

    // A serialized ScumMatch / round / seat view is fully excluded, never
    // merely token-scrubbed: a game-state blob is dropped whole.
    s = _redactGameState(s);

    // Opponent identifiers and seat names known to this install.
    for (final key in sensitiveKeys) {
      if (key.isNotEmpty) s = s.replaceAll(key, '[redacted]');
    }

    s = _replace(s, _audioPatterns, '[audio-redacted]');
    s = _replace(s, _peerIdPatterns, '[peer-redacted]');
    s = _replace(s, _cardPatterns, '[card-redacted]');
    s = _replace(s, _scorePatterns, '[scores-redacted]');

    if (s.length > maxReportLength) {
      s = '${s.substring(0, maxReportLength)}... [truncated]';
    }
    return s;
  }

  /// Build a scrubbed plain-text report naming the error type, its message and
  /// its stack. The type line is itself scrubbed, so a custom error class named
  /// after a seat can never leak either.
  String formatReport(Object error, StackTrace? stack) {
    final buffer = StringBuffer();
    buffer.writeln('ScumWithFriends crash report v1');
    buffer.writeln('type: ${scrub(error.runtimeType.toString())}');
    buffer.writeln('message: ${scrub(error.toString())}');
    if (stack != null) {
      buffer.writeln('stack:');
      buffer.writeln(scrub(stack.toString()));
    }
    return buffer.toString();
  }

  /// Format, scrub and persist an uncaught error. A crash report must never
  /// itself throw, so every failure is swallowed here.
  Future<void> report(Object error, StackTrace? stack) async {
    try {
      await persist(formatReport(error, stack));
    } catch (_) {
      // never propagate: reporting a crash must not create a new one
    }
  }

  Future<void> persist(String reportText) async {
    try {
      final resolver = reportPath;
      if (resolver == null) return;
      final path = await resolver();
      if (path == null || path.isEmpty) return;
      final file = File(path);
      await file.create(recursive: true);
      await file.writeAsString(reportText, flush: true);
    } catch (_) {
      // persisting a report must never throw back into the error zone
    }
  }

  // --- privacy patterns --------------------------------------------------

  static String _replace(String s, List<RegExp> patterns, String token) {
    for (final pattern in patterns) {
      s = s.replaceAllMapped(pattern, (_) => token);
    }
    return s;
  }

  static const _gameStateMarkers = <String>[
    '"scores"',
    '"initialScores"',
    '"roundPoints"',
    '"matchPoints"',
    '"catImageIndex"',
    '"isCat"',
    '"peerId"',
    '"handCounts"',
    '"protocolVersion"',
    '"localSeat"',
    '"game_command"',
    'ScumMatch',
    'OnlineSeat',
  ];

  static final _audioPatterns = <RegExp>[
    RegExp(r"data:audio/[^;,\s]*;\s*base64,[A-Za-z0-9+/=]+",
        caseSensitive: false),
    RegExp(r"assets/audio/[^\s,]+", caseSensitive: false),
    RegExp(r'[\w/.\-]*\.(?:mp3|wav|ogg|oga|opus|aac|m4a|flac)\b',
        caseSensitive: false),
    RegExp(r'[A-Za-z0-9+/]{120,}={0,2}'),
  ];

  static final _peerIdPatterns = <RegExp>[
    RegExp(r'\b(?:npub|nsec)1[0-9a-z]{6,}\b', caseSensitive: false),
    RegExp(r'\bpeer[_ -]?[0-9a-f]{12,}\b', caseSensitive: false),
    RegExp(r'\b[0-9a-f]{16,}\b', caseSensitive: false),
  ];

  static final _cardPatterns = <RegExp>[
    RegExp(r'\b(?:10|[2-9AJQK])\s?(?:♠|♥|♦|♣|[SHDC])\b'),
    RegExp(
      r'\b(?:two|three|four|five|six|seven|eight|nine|ten|jack|queen|king|ace)'
      r'\s+of\s+(?:clubs|diamonds|hearts|spades)\b',
      caseSensitive: false,
    ),
    RegExp(
      r'\b(?:clubs|diamonds|hearts|spades)\s+(?:two|three|four|five|six|'
      r'seven|eight|nine|ten|jack|queen|king|ace)\b',
      caseSensitive: false,
    ),
  ];

  static final _scorePatterns = <RegExp>[
    RegExp(
      r'"(?:scores|initialScores|roundPoints|matchPoints|handCounts)"'
      r'\s*:\s*\[[^\]]*\]',
      caseSensitive: false,
    ),
    RegExp(
      r'\b(?:scores?|roundPoints|matchPoints|points)\b\s*[:=]?\s*'
      r'(?:\[\s*-?\d+(?:\s*,\s*-?\d+)*\s*\]|-?\d+(?:\s*,\s*-?\d+)*)',
      caseSensitive: false,
    ),
  ];

  static String _redactGameState(String s) {
    final lower = s.toLowerCase();
    var markers = 0;
    for (final marker in _gameStateMarkers) {
      if (lower.contains(marker.toLowerCase())) markers++;
    }
    if (markers >= 2) return '[game-state-redacted]';
    return s;
  }
}
