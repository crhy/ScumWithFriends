import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart' show compute;
import 'package:scum_with_friends/bot_level.dart';
import 'package:scum_with_friends/cards/card.dart';
import 'package:scum_with_friends/online/host_snapshot.dart';
import 'package:scum_with_friends/online/host_snapshot.dart' as migration;
import 'package:scum_with_friends/online/scum_transport.dart';
import 'package:scum_with_friends/scum/scum.dart';
import 'package:scum_with_friends/scum/scum_ai.dart';
import 'package:scum_with_friends/scum/scum_ruthless.dart';

class OnlineSeat {
  final int seat;
  final String name;
  final String? peerId;
  final bool isCat;
  final int catImageIndex;

  /// A human seat whose connection dropped inside [ScumNetworkHost.seatGrace].
  /// They still own the seat and their hand stays in the round; the other
  /// seats show them ghosted until they reconnect or the grace expires.
  final bool away;

  const OnlineSeat({
    required this.seat,
    required this.name,
    required this.peerId,
    required this.isCat,
    required this.catImageIndex,
    this.away = false,
  });

  Map<String, dynamic> toJson() => {
    'seat': seat,
    'name': name,
    'peerId': peerId,
    'isCat': isCat,
    'catImageIndex': catImageIndex,
    'away': away,
  };

  factory OnlineSeat.fromJson(Map<String, dynamic> json) => OnlineSeat(
    seat: json['seat'] as int,
    name: json['name'] as String,
    peerId: json['peerId'] as String?,
    isCat: json['isCat'] as bool? ?? false,
    catImageIndex: json['catImageIndex'] as int? ?? 0,
    away: json['away'] as bool? ?? false,
  );

  OnlineSeat asCat({required String catName}) => OnlineSeat(
    seat: seat,
    name: catName,
    peerId: null,
    isCat: true,
    catImageIndex: catImageIndex,
    away: false,
  );

  OnlineSeat withAway(bool away) => OnlineSeat(
    seat: seat,
    name: name,
    peerId: peerId,
    isCat: isCat,
    catImageIndex: catImageIndex,
    away: away,
  );
}

class HumanPlayer {
  final String peerId;
  final String name;

  const HumanPlayer(this.peerId, this.name);
}

class OnlineTrickAction {
  final int player;
  final String cards;

  const OnlineTrickAction({required this.player, required this.cards});

  bool get isPass => cards.isEmpty;

  Map<String, dynamic> toJson() => {'player': player, 'cards': cards};

  factory OnlineTrickAction.fromJson(Map<String, dynamic> json) =>
      OnlineTrickAction(
        player: json['player'] as int,
        cards: json['cards'] as String? ?? '',
      );
}

/// A privacy-filtered projection of the authoritative game state for one seat.
class OnlineScumView {
  final int localSeat;
  final List<OnlineSeat> seats;
  final List<int> scores;
  final int roundsCompleted;
  final int totalRounds;
  final bool firstRound;
  final String roundStatus;
  final bool roundOver;
  final bool matchOver;
  final int currentPlayer;
  final List<int> handCounts;
  final List<int?> finishPositions;
  final String hand;
  final String receivedCards;
  final String role;
  final List<String> roleNames;
  final int tradeCardsRequired;
  final List<String> legalPlays;
  final bool canPass;
  final List<OnlineTrickAction> trickActions;

  /// The trick that just ended, so the winning play can be seen before the
  /// next lead. Empty from hosts that predate it.
  final List<OnlineTrickAction> lastTrickActions;

  /// The seat that deals the next round: seat 0, or the friend who took over
  /// after the original host left.
  final int hostSeat;
  final List<int> winningSeats;

  const OnlineScumView({
    required this.localSeat,
    required this.seats,
    required this.scores,
    required this.roundsCompleted,
    required this.totalRounds,
    required this.firstRound,
    required this.roundStatus,
    required this.roundOver,
    required this.matchOver,
    required this.currentPlayer,
    required this.handCounts,
    required this.finishPositions,
    required this.hand,
    required this.receivedCards,
    required this.role,
    required this.roleNames,
    required this.tradeCardsRequired,
    required this.legalPlays,
    required this.canPass,
    required this.trickActions,
    this.lastTrickActions = const [],
    this.hostSeat = 0,
    required this.winningSeats,
  });

  Map<String, dynamic> toJson() => {
    'localSeat': localSeat,
    'seats': [for (final seat in seats) seat.toJson()],
    'scores': scores,
    'roundsCompleted': roundsCompleted,
    'totalRounds': totalRounds,
    'firstRound': firstRound,
    'roundStatus': roundStatus,
    'roundOver': roundOver,
    'matchOver': matchOver,
    'currentPlayer': currentPlayer,
    'handCounts': handCounts,
    'finishPositions': finishPositions,
    'hand': hand,
    'receivedCards': receivedCards,
    'role': role,
    'roleNames': roleNames,
    'tradeCardsRequired': tradeCardsRequired,
    'legalPlays': legalPlays,
    'canPass': canPass,
    'trickActions': [for (final action in trickActions) action.toJson()],
    'lastTrickActions': [
      for (final action in lastTrickActions) action.toJson(),
    ],
    'hostSeat': hostSeat,
    'winningSeats': winningSeats,
  };

  factory OnlineScumView.fromJson(Map<String, dynamic> json) => OnlineScumView(
    localSeat: json['localSeat'] as int,
    seats: (json['seats'] as List)
        .map((v) => OnlineSeat.fromJson(Map<String, dynamic>.from(v as Map)))
        .toList(),
    scores: List<int>.from(json['scores'] as List),
    roundsCompleted: json['roundsCompleted'] as int,
    totalRounds: json['totalRounds'] as int,
    firstRound: json['firstRound'] as bool,
    roundStatus: json['roundStatus'] as String,
    roundOver: json['roundOver'] as bool,
    matchOver: json['matchOver'] as bool,
    currentPlayer: json['currentPlayer'] as int,
    handCounts: List<int>.from(json['handCounts'] as List),
    finishPositions: (json['finishPositions'] as List)
        .map((v) => v as int?)
        .toList(),
    hand: json['hand'] as String? ?? '',
    receivedCards: json['receivedCards'] as String? ?? '',
    role: json['role'] as String? ?? 'Citizen',
    roleNames: List<String>.from(json['roleNames'] as List? ?? const []),
    tradeCardsRequired: json['tradeCardsRequired'] as int? ?? 0,
    legalPlays: List<String>.from(json['legalPlays'] as List? ?? const []),
    canPass: json['canPass'] as bool? ?? false,
    trickActions: _actionsFromJson(json['trickActions']),
    lastTrickActions: _actionsFromJson(json['lastTrickActions']),
    hostSeat: json['hostSeat'] as int? ?? 0,
    winningSeats: List<int>.from(json['winningSeats'] as List? ?? const []),
  );

  static List<OnlineTrickAction> _actionsFromJson(Object? json) => [
    for (final v in json as List? ?? const [])
      OnlineTrickAction.fromJson(Map<String, dynamic>.from(v as Map)),
  ];

  OnlineSeat get localPlayer => seats[localSeat];
}

typedef PeerSender = Future<bool> Function(
  String peerId,
  Map<String, dynamic> message,
);

/// Owns the one canonical ScumMatch for an online room.
///
/// The host validates commands, runs cat turns, and distributes a separately
/// filtered view to each human peer. A host that starts the room plays seat
/// 0; after a host-migration takeover (f264) the adopted successor plays its
/// own seat - see [hostSeat].
///
/// The transport is injectable: a live room uses the WebRTC data channel of
/// `PeerMesh` (which implements [ScumTransport] via its `game` channel), while
/// tests use [InMemoryScumTransport].
class ScumNetworkHost {
  static const _catNames = ['Mochi', 'Pixel', 'Beans', 'Luna'];

  /// How long a dropped friend keeps their seat. Their seat is marked away,
  /// their hand and turn stay in the round, and the same peerId (an install IS
  /// its pubkey, so a reconnect is the same peer) reclaims it. Only after this
  /// window does a cat take the seat over.
  static const seatGrace = Duration(seconds: 45);

  /// The online game protocol this host speaks. Every host->peer message
  /// carries it, and every peer->host `game_command` must carry the same
  /// value; a command with a missing or mismatched version is ignored. Peers
  /// on another version are, by design, spoken to as if they were not there.
  static const protocolVersion = 1;

  final Random rng;
  final ScumTransport transport;
  late final ScumMatch match;
  late List<OnlineSeat> seats;

  /// The seat this device plays and consumes locally: seat 0 for a host that
  /// started the room itself, and the adopted successor's own seat after a
  /// host-migration takeover (f264). Nothing else about the room moves.
  final int hostSeat;

  final Map<String, int> _seatByPeer = {};
  // Highest inbound sequence number accepted for each seat. A peer numbers its
  // own commands; the host keeps the highest per seat and drops anything not
  // strictly greater (duplicate/out-of-order replays). Cleared when the seat
  // is released (disconnect/expiry), so a fresh peer starts clean.
  final Map<int, int> _lastSeqBySeat = {};
  final Map<String, Timer> _graceTimers = {};
  // Strictly increasing seq for the canonical host_snapshot messages the
  // elected successor keeps (f261 host-migration groundwork).
  int _snapshotSeq = 0;
  /// Survivors' re-host (f282): the seq of the snapshot this host adopted,
  /// which every `rehost_survivors` signal carries, and the seats this host
  /// has pointed at itself but has no re-registration for yet.
  int? _adoptedSnapshotSeq;
  final Set<String> _rehostPending = {};
  final Duration _graceWindow;

  /// Pause before each cat's turn, so everyone sees every card land; twice as
  /// long when a trick has just been won. With [Duration.zero] the cats play
  /// their turns at once (tests).
  static const defaultCatTurnDelay = Duration(milliseconds: 900);
  final Duration catTurnDelay;

  /// How well the cats in the empty seats play.
  final BotLevel botLevel;
  Timer? _catTimer;
  bool _catThinking = false;
  bool _closed = false;
  final _localViews = StreamController<OnlineScumView>.broadcast();

  ScumNetworkHost({
    required List<HumanPlayer> humans,
    ScumTransport? transport,
    PeerSender? sendToPeer,
    Random? random,
    int numRounds = 8,
    Duration? graceWindow,
    this.catTurnDelay = defaultCatTurnDelay,
    this.botLevel = BotLevel.hard,
  }) : transport = _resolveTransport(transport, sendToPeer),
       rng = random ?? Random(),
       hostSeat = 0,
       _graceWindow = graceWindow ?? seatGrace {
    if (humans.isEmpty || humans.length > 4) {
      throw ArgumentError('Online Scum requires 1-4 human players.');
    }

    final catIndices = [0, 1, 2, 3]..shuffle(rng);
    seats = List.generate(4, (seat) {
      if (seat < humans.length) {
        final human = humans[seat];
        _seatByPeer[human.peerId] = seat;
        return OnlineSeat(
          seat: seat,
          name: human.name,
          peerId: human.peerId,
          isCat: false,
          catImageIndex: catIndices[seat],
        );
      }
      return OnlineSeat(
        seat: seat,
        name: _catNames[catIndices[seat] % _catNames.length],
        peerId: null,
        isCat: true,
        catImageIndex: catIndices[seat],
      );
    });

    final rules = ScumRuleSet()
      ..numPlayers = 4
      ..numRounds = numRounds;
    match = ScumMatch(rules, rng);
    _advanceCats();
  }

  /// Host-migration takeover (f264, ROADMAP v0.2 "Host migration if the
  /// original host drops"): the ONE guest holding the host's latest
  /// validated `host_snapshot` - it can only be the elected successor -
  /// adopts the match and finishes it on its own device.
  ///
  /// The snapshot must pass the very guest-side gate: [validateSnapshot]
  /// against the departed host (who always held seat 0) and exactly the
  /// adopted [snapshotSeq] - a foreign `from`, a foreign protocol version,
  /// or any duplicate/non-increasing seq is refused, never applied. Seats
  /// keep their seat indices, so scores and round positions never move;
  /// the successor plays its own seat ([hostSeat]) while the departed
  /// host's seat and any unreachable human seats go to cats through the
  /// existing [replaceDisconnectedPeerWithCat] machinery. Randomness is
  /// only used for future deals, so the match comes back through
  /// [ScumMatch.fromJson] dealing on the successor's OWN rng, and
  /// `_snapshotSeq` resumes at the adopted seq so later snapshots keep
  /// strictly increasing (the f261 rule).
  ScumNetworkHost.adopted({
    required Map<String, dynamic> snapshot,
    required String successorPeerId,
    required List<OnlineSeat> adoptedSeats,
    required int snapshotSeq,
    ScumTransport? transport,
    PeerSender? sendToPeer,
    Random? random,
    Duration? graceWindow,
    this.catTurnDelay = defaultCatTurnDelay,
    this.botLevel = BotLevel.hard,
  }) : transport = _resolveTransport(transport, sendToPeer),
       rng = random ?? Random(),
       hostSeat = _hostSeatFor(successorPeerId, adoptedSeats),
       _graceWindow = graceWindow ?? seatGrace {
    if (adoptedSeats.length != 4 || hostSeat < 0) {
      throw ArgumentError(
        'An adopted room needs four seats, with the successor holding one.',
      );
    }
    if (adoptedSeats[0].peerId == null ||
        snapshot['seq'] != snapshotSeq ||
        !validateSnapshot(
          snapshot,
          adoptedSeats[0].peerId!,
          snapshotSeq - 1,
        )) {
      throw ArgumentError(
        'Only the successor\'s own latest validated snapshot may be adopted.',
      );
    }
    seats = List<OnlineSeat>.from(adoptedSeats);
    for (final seat in seats) {
      final peerId = seat.peerId;
      if (!seat.isCat && peerId != null) _seatByPeer[peerId] = seat.seat;
    }
    match = ScumMatch.fromJson(
      Map<String, dynamic>.from(snapshot['match'] as Map),
      rng,
    );
    _snapshotSeq = snapshotSeq;
    _adoptedSnapshotSeq = snapshotSeq;
    _advanceCats();
  }

  static int _hostSeatFor(String successorPeerId, List<OnlineSeat> seats) {
    for (final seat in seats) {
      if (seat.peerId == successorPeerId) return seat.seat;
    }
    return -1;
  }

  static ScumTransport _resolveTransport(
    ScumTransport? transport,
    PeerSender? sendToPeer,
  ) {
    if (transport != null) return transport;
    if (sendToPeer != null) return PeerSenderTransport(sendToPeer);
    throw ArgumentError('ScumNetworkHost requires a transport or sendToPeer.');
  }

  Stream<OnlineScumView> get localViews => _localViews.stream;
  int? seatForPeer(String peerId) => _seatByPeer[peerId];

  /// The host-migration successor right now: the lowest hex peerId among the
  /// current human guests, re-elected on every join/leave/seat change because
  /// it is read from the live seat map. Null when no human guest exists -
  /// cats and the host (seat 0) are never elected, so a host with no human
  /// guests sends no snapshots at all.
  String? get _successor => electedSuccessor(
    seats[hostSeat].peerId ?? '',
    [
      for (final entry in _seatByPeer.entries)
        if (entry.value != hostSeat && !seats[entry.value].isCat) entry.key,
    ],
  );

  OnlineScumView viewForSeat(int seat) {
    final round = match.currentRound;
    final roundOver = round.isOver();
    final matchOver = match.isMatchOver();
    final currentPlayer = round.status == ScumRoundStatus.playing && !roundOver
        ? round.currentPlayerIndex()
        : -1;

    final hand = [...round.players[seat].hand]
      ..sort((a, b) {
        final rank = b.rank.index.compareTo(a.rank.index);
        return rank != 0 ? rank : b.suit.index.compareTo(a.suit.index);
      });

    final legalPlays = currentPlayer == seat
        ? [
            for (final cards in round.legalPlaysForCurrentPlayer())
              PlayingCard.stringFromCards(cards),
          ]
        : const <String>[];

    var tradeCardsRequired = 0;
    if (round.status == ScumRoundStatus.trading) {
      final needed = round.numCardsToSelectForTrade(seat);
      if (needed > 0 && round.tradeSelections[seat].length != needed) {
        tradeCardsRequired = needed;
      }
    }

    return OnlineScumView(
      localSeat: seat,
      seats: List.unmodifiable(seats),
      scores: List.unmodifiable(match.scores),
      roundsCompleted: match.roundsCompleted,
      totalRounds: match.rules.numRounds,
      firstRound: round.firstRound,
      roundStatus: round.status.name,
      roundOver: roundOver,
      matchOver: matchOver,
      currentPlayer: currentPlayer,
      handCounts: [for (final player in round.players) player.hand.length],
      finishPositions: [
        for (final player in round.players) player.finishPosition,
      ],
      hand: PlayingCard.stringFromCards(hand),
      receivedCards: PlayingCard.stringFromCards(
        round.players[seat].receivedCards,
      ),
      role: round.displayNameForPlayer(seat),
      roleNames: [
        for (var i = 0; i < round.players.length; i++)
          round.displayNameForPlayer(i),
      ],
      tradeCardsRequired: tradeCardsRequired,
      legalPlays: legalPlays,
      canPass: currentPlayer == seat && round.canCurrentPlayerPass(),
      trickActions: _onlineActions(round.currentTrick),
      lastTrickActions: _onlineActions(round.lastTrick),
      hostSeat: hostSeat,
      winningSeats: matchOver ? match.winningPlayers() : const [],
    );
  }

  static List<OnlineTrickAction> _onlineActions(ScumTrick? trick) => [
    for (final action in trick?.actions ?? const <ScumTrickAction>[])
      OnlineTrickAction(
        player: action.player,
        cards: PlayingCard.stringFromCards(action.cards),
      ),
  ];

  Future<void> broadcast() async {
    // hostSeat is the seat this device plays: seat 0 for a fresh host, the
    // adopted successor's own seat after a host-migration takeover.
    if (!_localViews.isClosed) {
      _localViews.add(viewForSeat(hostSeat));
    }
    for (final entry in _seatByPeer.entries) {
      final peerId = entry.key;
      final seat = entry.value;
      if (seat == hostSeat) continue;
      await transport.send(peerId, {
        'type': 'game_state',
        'protocolVersion': protocolVersion,
        'view': viewForSeat(seat).toJson(),
      });
    }
    await _sendHostSnapshot();
  }

  /// Host-migration groundwork (f261): after every host->peer state
  /// distribution, the elected successor - never any other guest - gets one
  /// canonical `host_snapshot` of the match, its seq strictly increasing.
  /// Ordinary guests still never receive the canonical JSON.
  Future<void> _sendHostSnapshot() async {
    final hostPeerId = seats[hostSeat].peerId;
    final successor = _successor;
    if (hostPeerId == null || successor == null) return;
    await transport.send(
      successor,
      buildSnapshot(hostPeerId, ++_snapshotSeq, match),
    );
  }

  /// Survivors' re-host (f282): this device adopted the room, so every seat
  /// that still holds a human peerId must point its game channel at THIS
  /// device instead of the departed host. [migration.rehostSurvivors] emits
  /// the signal over the very transport this host already owns - in the live
  /// room that is `PeerMesh`, whose game channel is re-opened on the WebRTC
  /// connection the mesh shares with every human, so no new transport and no
  /// protocol version change - and remembers the seats still owed one, so the
  /// lobby can resend it the moment a channel finishes opening.
  /// [onlyPeerId] narrows the emit to one seat.
  Future<void> rehostSurvivors({String? onlyPeerId}) async {
    final newHostPeerId = seats[hostSeat].peerId;
    if (newHostPeerId == null) return;
    final targets = [
      for (final peerId in survivorPeers(newHostPeerId, seats))
        if (onlyPeerId == null || peerId == onlyPeerId) peerId,
    ];
    if (targets.isEmpty) return;
    _rehostPending.addAll(targets);
    await migration.rehostSurvivors(
      transport,
      newHostPeerId,
      _adoptedSnapshotSeq ?? _snapshotSeq,
      targets,
    );
  }

  /// True while [peerId]'s seat has been pointed at this adopted host but has
  /// not re-registered over its game channel yet.
  bool rehostPendingFor(String peerId) => _rehostPending.contains(peerId);

  /// The survivor answered on the new game channel: its seat is re-registered
  /// with the adopted host and its filtered view resumes at once. The seat
  /// index, hand and place in the round never moved, so nothing else replays.
  /// False for a seat this host never re-hosted.
  Future<bool> confirmRehostedSeat(String peerId) async {
    final seat = _seatByPeer[peerId];
    if (seat == null || !_rehostPending.contains(peerId)) return false;
    _rehostPending.remove(peerId);
    if (seats[seat].away) seats[seat] = seats[seat].withAway(false);
    await broadcast();
    return true;
  }

  Future<void> acceptPeerMessage(
    String peerId,
    Map<String, dynamic> message,
  ) async {
    // Survivors' re-host (f282): the survivor's first message on the game
    // channel that now points at the adopted host re-registers its seat. It
    // carries the host's protocol version like every guest message, and a
    // seat this host never re-hosted is refused like anything else from a
    // stranger.
    if (message['type'] == 'rehost_ack') {
      if (message['protocolVersion'] != protocolVersion) return;
      await confirmRehostedSeat(peerId);
      return;
    }
    final seat = _seatByPeer[peerId];
    if (seat == null || message['type'] != 'game_command') return;
    // Protocol version: a command that does not carry the host's version is
    // ignored, exactly like today's malformed messages - no game_error, no
    // throw to the room. Peers that never negotiate a version never act.
    if (message['protocolVersion'] != protocolVersion) return;
    // Sequence: the peer numbers its own commands. The host keeps the highest
    // accepted for this seat and drops any command whose seq is not strictly
    // greater, so a duplicate or out-of-order replay applies at most once.
    final seq = message['seq'];
    if (seq is int) {
      final last = _lastSeqBySeat[seat];
      if (last != null && seq <= last) return;
      _lastSeqBySeat[seat] = seq;
    }
    await submitCommand(seat, message);
  }

  Future<void> submitCommand(int seat, Map<String, dynamic> command) async {
    try {
      final round = match.currentRound;
      switch (command['command']) {
        case 'play':
          _requireTurn(seat);
          final cards = PlayingCard.cardsFromString(command['cards'] as String);
          round.playCards(cards);
          break;
        case 'pass':
          _requireTurn(seat);
          round.pass();
          break;
        case 'trade':
          if (round.status != ScumRoundStatus.trading) {
            throw StateError('The round is not trading.');
          }
          final cards = PlayingCard.cardsFromString(command['cards'] as String);
          round.setTradeSelection(seat, cards);
          if (round.readyToExchange()) {
            round.exchangeCards();
          }
          break;
        case 'next_round':
          if (seat != hostSeat) {
            throw StateError('Only the host advances rounds.');
          }
          if (!round.isOver()) throw StateError('The round is not over.');
          if (!match.isMatchOver()) match.finishRound();
          break;
        default:
          throw ArgumentError('Unknown game command.');
      }
      _advanceCats();
      await broadcast();
    } catch (error) {
      final peerId = seats[seat].peerId;
      if (seat == hostSeat) {
        if (!_localViews.isClosed) _localViews.add(viewForSeat(hostSeat));
      } else if (peerId != null) {
        await transport.send(peerId, {
          'type': 'game_error',
          'protocolVersion': protocolVersion,
          'message': error.toString(),
        });
      }
    }
  }

  void _requireTurn(int seat) {
    final round = match.currentRound;
    if (round.status != ScumRoundStatus.playing ||
        round.isOver() ||
        round.currentPlayerIndex() != seat) {
      throw StateError('It is not seat $seat\'s turn.');
    }
  }

  /// Plays every cat turn that is due: at once without a [catTurnDelay],
  /// otherwise one at a time with a broadcast after each.
  void _advanceCats() {
    if (catTurnDelay == Duration.zero) {
      _playCats();
      return;
    }
    _playCats(tradesOnly: true);
    if (_closed || _catThinking || _catTimer != null || !_isCatTurn) return;
    final round = match.currentRound;
    final trickJustWon =
        round.currentTrick.actions.isEmpty && round.lastTrick != null;
    _catTimer = Timer(catTurnDelay * (trickJustWon ? 2 : 1), () {
      _catTimer = null;
      unawaited(_playOneCatTurn());
    });
  }

  bool get _isCatTurn {
    if (match.isMatchOver()) return false;
    final seat = match.currentRound.currentPlayerIndex();
    return seat >= 0 && seats[seat].isCat;
  }

  Future<void> _playOneCatTurn() async {
    if (_closed || !_isCatTurn) return;
    final round = match.currentRound;
    final seat = round.currentPlayerIndex();
    List<PlayingCard>? cards;
    if (botLevel == BotLevel.ruthless) {
      _catThinking = true;
      try {
        cards = await compute(
          computeRuthlessPlay,
          ScumSearchRequest.fromRound(round, seat),
        );
      } catch (_) {
        // The search failed: the standard play below still keeps the game going.
      } finally {
        _catThinking = false;
      }
      // Nobody else can act on a cat's turn, but the game may have closed.
      if (_closed || !identical(round, match.currentRound)) return;
    }
    _playCat(round, seat, cards);
    _advanceCats();
    await broadcast();
  }

  void _playCats({bool tradesOnly = false}) {
    if (match.isMatchOver()) return;
    var safety = 0;
    while (safety++ < 500) {
      final round = match.currentRound;
      if (round.isOver()) return;

      if (round.status == ScumRoundStatus.trading) {
        for (int seat = 0; seat < 4; seat++) {
          if (!seats[seat].isCat) continue;
          final needed = round.numCardsToSelectForTrade(seat);
          if (needed <= 0 || round.tradeSelections[seat].length == needed) {
            continue;
          }
          final cards = chooseCardsToGive(
            ScumTradeRequest(
              hand: round.players[seat].hand,
              count: needed,
              myRole: round.roleForPlayer(seat),
            ),
          );
          round.setTradeSelection(seat, cards);
        }
        if (round.readyToExchange()) {
          round.exchangeCards();
          continue;
        }
        return;
      }

      final current = round.currentPlayerIndex();
      if (tradesOnly || current < 0 || !seats[current].isCat) return;
      _playCat(round, current, null);
    }
    throw StateError('Cat turn safety limit exceeded.');
  }

  /// Plays one turn for the cat in [seat]: [chosen], or its own choice.
  void _playCat(ScumRound round, int seat, List<PlayingCard>? chosen) {
    var cards =
        chosen ??
        chooseScumPlayAtLevel(
          ScumPlayRequest.fromRound(round, seat),
          rng,
          botLevel,
        );
    if (cards.isNotEmpty &&
        !isValidPlay(round.players[seat].hand, cards, round.currentTrick)) {
      cards = const [];
    }
    if (cards.isEmpty && !round.canCurrentPlayerPass()) {
      final legal = round.legalPlaysForCurrentPlayer();
      if (legal.isNotEmpty) cards = legal.first;
    }
    if (cards.isEmpty) {
      round.pass();
    } else {
      round.playCards(List.of(cards));
    }
  }

  /// True while [peerId] holds a seat that is waiting out the reconnect grace.
  bool seatIsAway(String peerId) {
    final seat = _seatByPeer[peerId];
    return seat != null && seats[seat].away;
  }

  /// A friend's connection dropped. Their seat is held for [seatGrace]: it is
  /// marked away, the mapping, their hand and their place in the round all
  /// stay, and the other seats see a ghost. [resumeSeat] wins the seat back;
  /// when the window expires [replaceDisconnectedPeerWithCat] runs.
  Future<void> markPeerAway(String peerId) async {
    final seat = _seatByPeer[peerId];
    // The host seat and cat seats never go away, and a second drop of the
    // same peer must not restart (or stack) the window.
    if (seat == null || seat == hostSeat || seats[seat].isCat || seats[seat].away) {
      return;
    }
    seats[seat] = seats[seat].withAway(true);
    _graceTimers[peerId]?.cancel();
    _graceTimers[peerId] = Timer(_graceWindow, () {
      _graceTimers.remove(peerId);
      unawaited(replaceDisconnectedPeerWithCat(peerId));
    });
    await broadcast();
  }

  /// The same peer is back inside the grace window: clear the away flag and
  /// resume their filtered view. Their seat, hand and turn never moved, so
  /// nothing else has to be replayed. Returns false when the window already
  /// expired, which leaves the seat alone: that peer joins as a fresh player.
  Future<bool> resumeSeat(String peerId) async {
    final seat = _seatByPeer[peerId];
    if (seat == null || !seats[seat].away) return false;
    _graceTimers.remove(peerId)?.cancel();
    seats[seat] = seats[seat].withAway(false);
    await broadcast();
    return true;
  }

  /// The reconnect grace is over, or their network refuses peer-to-peer: hand
  /// the seat to a cat so the remaining friends can finish. Host migration is
  /// a later phase.
  Future<void> replaceDisconnectedPeerWithCat(String peerId) async {
    _graceTimers.remove(peerId)?.cancel();
    final seat = _seatByPeer.remove(peerId);
    if (seat == null || seat == hostSeat) return;
    // The seat is released: forget its sequence counter so the next occupant
    // (a cat, or a fresh join after a real reconnect) starts clean.
    _lastSeqBySeat.remove(seat);
    final old = seats[seat];
    seats[seat] = old.asCat(
      catName: _catNames[old.catImageIndex % _catNames.length],
    );
    _advanceCats();
    await broadcast();
  }

  Future<void> close() async {
    _closed = true;
    _catTimer?.cancel();
    for (final timer in _graceTimers.values) {
      timer.cancel();
    }
    _graceTimers.clear();
    await _localViews.close();
  }
}
