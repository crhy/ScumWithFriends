import 'dart:async';

import '../diagnostics/crash_report.dart';
import 'identity.dart';
import 'signaling_client.dart';

/// Discover: start a game with 1-3 random strangers, no coordinator needed.
///
/// rhY 2026-11-27: "a random discover feature wherein you can start a game
/// with 1-3 strangers." This rides the existing Nostr rendezvous (see
/// signaling_client.dart): a seeker publishes an EPHEMERAL, signed kind 20002
/// "seeking a game" event on the fixed tag `swf-discover-v1` to every relay.
/// The signature by the seeker's own identity key is the proof of liveness -
/// nobody can seek on someone else's behalf, and there is no server of ours.
///
/// Matching is deterministic, so seekers never need to agree on anything:
/// among seekers seen in the last ~30 seconds, the LOWEST pubkey hosts the
/// table and invites the next 1-3 seekers (oldest first); everyone else
/// waits for that invite and joins, or keeps seeking until the next round.
/// Protocol versions must match or seekers ignore each other entirely.
///
/// Strangers are NEVER auto-friended: the lobby asks "Add <name> as a
/// friend?" per player after a Discover match. In Discover games the
/// camera starts OFF (mic on); each player turns theirs on themselves.
const discoverProtocolVersion = 2;

/// Seekers we ignore mid-match because they vanished.
class DiscoverCancelledException implements Exception {
  const DiscoverCancelledException();
}

class DiscoverSeeker {
  final String pubkey;
  final String name;
  final DateTime firstSeenAt;
  DateTime lastSeenAt;

  DiscoverSeeker({
    required this.pubkey,
    required this.name,
    required this.firstSeenAt,
    required this.lastSeenAt,
  });
}

class DiscoverOutcome {
  /// The signaling client that produced this match: the lobby takes it over
  /// as host (we created the room) or guest (we joined the invite).
  final SignalingClient signaling;
  final RoomReady room;

  /// True when this install is the table's host.
  final bool isHost;

  /// True when nobody else showed up and cats fill the empty seats.
  final bool solo;

  final String hostPubkey;

  /// The strangers in the match (pubkeys, never added to Friends).
  final List<String> strangers;

  const DiscoverOutcome({
    required this.signaling,
    required this.room,
    required this.isHost,
    required this.solo,
    required this.hostPubkey,
    required this.strangers,
  });
}

/// Progress for the searching screen: how many players were found so far.
class DiscoverStatus {
  /// Players found besides us, within the freshness window.
  final int playersFound;

  DiscoverStatus({required this.playersFound});
}

/// One Discover attempt: publish seeks, listen, and elect one host from the
/// deterministic pubkey order. Exactly one outcome resolves: hosting (with
/// or without solo cats), joined, cancel or failure.
class DiscoverSession {
  static const defaultHeartbeat = Duration(seconds: 10);
  static const defaultFreshness = Duration(seconds: 30);
  static const defaultWindow = Duration(seconds: 6);
  static const defaultSoloWait = Duration(seconds: 12);
  static const defaultTick = Duration(milliseconds: 750);

  final SignalingClient signaling;
  final String displayName;

  /// How often we re-sign our seek ("we are still here").
  final Duration heartbeat;

  /// Seekers are only counted while at least one seek is this fresh.
  final Duration freshness;

  /// Gather seekers at least this long before hosting, so two players who
  /// press Discover at nearly the same time end up in ONE table.
  final Duration window;

  /// A lone seeker starts with cats after waiting this long.
  final Duration soloWait;

  /// Matchmaking evaluation interval.
  final Duration tick;

  /// Table size: four seats, so the host invites at most 3 strangers.
  static const int tableSeats = 4;

  final _status = StreamController<DiscoverStatus>.broadcast();
  final _completer = Completer<DiscoverOutcome>();
  final _seekers = <String, DiscoverSeeker>{};
  /// Every pubkey that ever showed a compatible seek this round: invites
  /// from these count even after their heartbeat expired mid-handshake.
  final _everSeenSeen = <String>{};

  StreamSubscription<Map<String, dynamic>>? _eventsSub;
  Timer? _tickTimer;
  Timer? _heartbeatTimer;
  /// The Discover display names this session registered with the crash
  /// reporter (f285): a seeker's name is published long before it joins a
  /// room, so a crash while still gathering strangers could echo it. The
  /// session holds exactly these out of reports and forgets them when the
  /// attempt finishes.
  final Set<String> _registeredStrangerNames = {};
  DateTime _startedAt = DateTime.now();
  bool _done = false;
  bool _committed = false;
  bool _accepting = false;

  DiscoverSession({
    required this.signaling,
    required this.displayName,
    this.heartbeat = defaultHeartbeat,
    this.freshness = defaultFreshness,
    this.window = defaultWindow,
    this.soloWait = defaultSoloWait,
    this.tick = defaultTick,
  });

  Stream<DiscoverStatus> get status => _status.stream;

  Future<DiscoverOutcome> get outcome => _completer.future;

  bool get isDone => _done;

  Future<void> start() async {
    await signaling.connect();
    signaling.subscribeDiscover();
    _eventsSub = signaling.events.listen(_onEvent);
    _startedAt = DateTime.now();
    _publishSeek();
    _heartbeatTimer = Timer.periodic(heartbeat, (_) => _publishSeek());
    _tickTimer = Timer.periodic(tick, (_) => _evaluate());
  }

  /// Stop seeking; leaves the signaling client (and any room we created)
  /// for its owner - the pages own client lifecycle, not DiscoverSession.
  Future<void> cancel() async {
    if (_done) return;
    _done = true;
    _stopTimers();
    if (!_completer.isCompleted) {
      _completer.completeError(const DiscoverCancelledException());
    }
  }

  Future<void> close() async {
    _stopTimers();
    await _eventsSub?.cancel();
    _eventsSub = null;
    if (!_status.isClosed) await _status.close();
  }

  int _beat = 0;

  void _publishSeek() {
    // The beat counter keeps every heartbeat a new signed event: same
    // content in the same second would hash to the same event id, and
    // relays and dedupe would then eat the freshness refresh.
    signaling.publishDiscoverSeek({
      'v': discoverProtocolVersion,
      'name': ScumIdentity.cleanName(displayName),
      'seats': tableSeats,
      'beat': ++_beat,
    });
  }

  void _onEvent(Map<String, dynamic> event) {
    if (_done) return;
    switch (event['type']) {
      case 'discover_seek':
        final seek = Map<String, dynamic>.from(event['seek'] as Map);
        // Seekers on another protocol version are ignored completely.
        if (seek['v'] != discoverProtocolVersion) return;
        final pubkey = event['from'] as String? ?? '';
        if (pubkey.isEmpty || pubkey == signaling.selfPubkey) return;
        final createdAt = DateTime.fromMillisecondsSinceEpoch(
          (event['createdAt'] as int? ?? 0) * 1000,
        );
        // created_at is second-granular (NIP-01), so a fresh seek can look
        // up to a second old on arrival: only reject clearly ancient
        // replays here. Freshness is tracked from RECEIPT time below.
        if (DateTime.now().difference(createdAt) >
            freshness + const Duration(seconds: 1)) {
          return;
        }
        _everSeenSeen.add(pubkey);
        final now = DateTime.now();
        final seen = _seekers[pubkey];
        if (seen == null) {
          final newSeeker = DiscoverSeeker(
            pubkey: pubkey,
            name: seek['name'] as String? ?? 'Stranger',
            firstSeenAt: now,
            lastSeenAt: now,
          );
          _seekers[pubkey] = newSeeker;
          // f285: this stranger may never join a room, so the lobby's
          // opponent path (f279) never sees this name. Register it while
          // the attempt runs so a crash that names it is scrubbed; repeat
          // sightings add nothing.
          if (newSeeker.name.isNotEmpty) {
            CrashReporter.registerSensitive([newSeeker.name]);
            _registeredStrangerNames.add(newSeeker.name);
          }
        } else {
          seen.lastSeenAt = now;
        }
      case 'room_invite':
        if (_committed || _accepting) return;
        final from = event['from'] as String? ?? '';
        final roomCode = event['roomCode'] as String? ?? '';
        if (from.isEmpty || roomCode.isEmpty) return;
        // Deterministic election: only the lowest pubkey among us can be our
        // host, and only someone who was actually seeking in this round.
        if (from.compareTo(signaling.selfPubkey) >= 0) return;
        if (!_everSeenSeen.contains(from)) return;
        _accepting = true;
        unawaited(_acceptHostInvite(from, roomCode));
    }
  }

  Set<String> _activeSeekerPubkeys() {
    final now = DateTime.now();
    _seekers.removeWhere(
      (_, seeker) => now.difference(seeker.lastSeenAt) > freshness,
    );
    return _seekers.keys.toSet();
  }

  /// The deterministic host: lowest pubkey among all active seekers.
  String _hostCandidate(Set<String> active) {
    var host = signaling.selfPubkey;
    for (final pubkey in active) {
      if (pubkey.compareTo(host) < 0) host = pubkey;
    }
    return host;
  }

  void _evaluate() {
    if (_done || _committed || _accepting) return;
    final active = _activeSeekerPubkeys();
    if (!_status.isClosed) {
      _status.add(DiscoverStatus(playersFound: active.length));
    }
    final elapsed = DateTime.now().difference(_startedAt);
    if (_hostCandidate(active) == signaling.selfPubkey && active.isNotEmpty) {
      if (elapsed >= window) unawaited(_hostAndInvite());
      return;
    }
    // Nobody else (or the elected host vanished): after a short wait with
    // nobody else, start with whoever is there and cats in the empty seats.
    if (elapsed >= soloWait) unawaited(_startSolo());
  }

  Future<void> _hostAndInvite() async {
    if (_committed) return;
    _committed = true;
    _stopTimers();
    try {
      final room = await signaling.createRoom(displayName: displayName);
      final invitees = (_seekers.values.toList()
            ..sort((a, b) {
              final byAge = a.firstSeenAt.compareTo(b.firstSeenAt);
              return byAge != 0 ? byAge : a.pubkey.compareTo(b.pubkey);
            }))
          .take(tableSeats - 1)
          .toList();
      for (final seeker in invitees) {
        await signaling.sendInvite(seeker.pubkey);
      }
      _complete(
        DiscoverOutcome(
          signaling: signaling,
          room: room,
          isHost: true,
          solo: false,
          hostPubkey: signaling.selfPubkey,
          strangers: [for (final seeker in invitees) seeker.pubkey],
        ),
      );
    } catch (error) {
      _fail(error);
    }
  }

  Future<void> _acceptHostInvite(String hostPubkey, String roomCode) async {
    try {
      final room = await signaling.joinRoom(
        roomCode: roomCode,
        displayName: displayName,
      );
      _complete(
        DiscoverOutcome(
          signaling: signaling,
          room: room,
          isHost: false,
          solo: false,
          hostPubkey: hostPubkey,
          strangers: [hostPubkey],
        ),
      );
    } catch (error) {
      _fail(error);
    }
  }

  Future<void> _startSolo() async {
    if (_committed) return;
    _committed = true;
    _stopTimers();
    try {
      final room = await signaling.createRoom(displayName: displayName);
      _complete(
        DiscoverOutcome(
          signaling: signaling,
          room: room,
          isHost: true,
          solo: true,
          hostPubkey: signaling.selfPubkey,
          strangers: const [],
        ),
      );
    } catch (error) {
      _fail(error);
    }
  }

  void _complete(DiscoverOutcome outcome) {
    if (_done) return;
    _done = true;
    _stopTimers();
    if (!_status.isClosed) {
      _status.add(
        DiscoverStatus(playersFound: outcome.strangers.length),
      );
    }
    if (!_completer.isCompleted) _completer.complete(outcome);
  }

  void _fail(Object error) {
    if (_done) return;
    _done = true;
    _stopTimers();
    if (!_completer.isCompleted) _completer.completeError(error);
  }

  void _stopTimers() {
    _tickTimer?.cancel();
    _heartbeatTimer?.cancel();
    _tickTimer = null;
    _heartbeatTimer = null;
    // The single shared finish point for host/join/cancel/fail: forget
    // exactly the strangers this session saw. No Discover display name
    // outlives the attempt; matching/hosting/voice behaviour is untouched.
    if (_registeredStrangerNames.isNotEmpty) {
      CrashReporter.clearSensitive(_registeredStrangerNames);
      _registeredStrangerNames.clear();
    }
  }
}
