import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:scum_with_friends/cards/card.dart';
import 'package:scum_with_friends/online/host_snapshot.dart';
import 'package:scum_with_friends/online/scum_network.dart';
import 'package:scum_with_friends/online/scum_transport.dart';

const matchSeed = 1234;
const matchRounds = 2;

/// One move applied to the live match, recorded verbatim so a second local
/// match can replay exactly the same commands.
class RecordedEvent {
  RecordedEvent.command(int this.seat, Map<String, dynamic> this.command)
      : peerId = null;
  RecordedEvent.leave(String this.peerId) : seat = null, command = null;

  final int? seat;
  final String? peerId;
  final Map<String, dynamic>? command;
}

/// A joined guest talking to the host over the in-memory transport: it only
/// ever acts on the privacy-filtered views the host delivers, exactly like a
/// real client holding a WebRTC game data channel.
class OnlineGuestClient {
  OnlineGuestClient(this.peerId, this.seat, this.host, this.violations);

  final String peerId;
  final int seat;
  final ScumNetworkHost host;
  final List<String> violations;

  OnlineScumView? view;
  final stateMessages = <OnlineScumView>[];
  final errors = <String>[];

  // The guest numbers its own commands; the host keeps the highest it has
  // seen for this seat and drops any command not strictly greater.
  int _seq = 0;

  // f261 groundwork: the elected successor guest is fed the canonical
  // host_snapshot messages. A guest validates and stores them for a future
  // host migration and never applies one to its view.
  int? lastSnapshotSeq;
  final snapshotSeqs = <int>[];

  void register(InMemoryScumTransport transport) {
    transport.registerPeer(peerId, handle);
  }

  /// Runs synchronously inside the host's broadcast, while the canonical
  /// match is exactly the state the delivered view was built from.
  /// Problems are recorded, never thrown: an exception here would be caught
  /// by the host's command error handler and look like a game_error.
  void handle(Map<String, dynamic> message) {
    switch (message['type']) {
      case 'game_state':
        final delivered = OnlineScumView.fromJson(
          Map<String, dynamic>.from(message['view'] as Map),
        );
        if (delivered.localSeat != seat) {
          violations.add('guest $peerId got a view for seat ${delivered.localSeat}');
        }
        final round = host.match.currentRound;
        final ownHand = PlayingCard.cardsFromString(delivered.hand).toSet();
        final received = PlayingCard.cardsFromString(delivered.receivedCards).toSet();
        final legal = {
          for (final set in delivered.legalPlays)
            ...PlayingCard.cardsFromString(set),
        };
        // The hand and legal plays must be exactly what this seat holds now.
        for (final card in {...ownHand, ...legal}) {
          if (!round.players[seat].hand.contains(card)) {
            violations.add('guest $peerId was sent a card it does not hold: $card');
          }
        }
        // No private card may belong to another seat's current hand.
        for (var other = 0; other < 4; other++) {
          if (other == seat) continue;
          for (final card in [...ownHand, ...received, ...legal]) {
            if (round.players[other].hand.contains(card)) {
              violations.add('guest $peerId leaked seat $other\'s card: $card');
            }
          }
        }
        stateMessages.add(delivered);
        view = delivered;
      case 'game_error':
        errors.add(message['message'] as String);
      case 'host_snapshot':
        if (validateSnapshot(message, host.seats[0].peerId!, lastSnapshotSeq)) {
          lastSnapshotSeq = message['seq'] as int;
          snapshotSeqs.add(lastSnapshotSeq!);
        }
        break;
      default:
        violations.add('guest $peerId received an unexpected message type: '
            '${message['type']}');
    }
  }

  Future<void> sendCommand(Map<String, dynamic> command) {
    return host.acceptPeerMessage(peerId, <String, dynamic>{
      'type': 'game_command',
      'protocolVersion': ScumNetworkHost.protocolVersion,
      'seq': ++_seq,
      ...command,
    });
  }
}

List<Object> matchSnapshot(ScumNetworkHost host) {
  final view = host.viewForSeat(0);
  return [
    view.scores,
    view.roundsCompleted,
    view.roundStatus,
    view.handCounts,
    [for (final a in view.trickActions) '${a.player}:${a.cards}'],
  ];
}

void main() {
  test('a host, two in-memory guests and one cat play a full online match',
      () async {
    final humans = const [
      HumanPlayer('host-peer', 'Host'),
      HumanPlayer('alice-peer', 'Alice'),
      HumanPlayer('bob-peer', 'Bob'),
    ];
    final privacyViolations = <String>[];

    final transport = InMemoryScumTransport();
    final host = ScumNetworkHost(
        catTurnDelay: Duration.zero,
      humans: humans,
      transport: transport,
      random: Random(matchSeed),
      numRounds: matchRounds,
    );
    final alice = OnlineGuestClient('alice-peer', 1, host, privacyViolations)
      ..register(transport);
    final bob = OnlineGuestClient('bob-peer', 2, host, privacyViolations)
      ..register(transport);
    await host.broadcast();
    expect(alice.view, isNotNull);
    expect(bob.view, isNotNull);

    // Seat layout: host seat 0, two human guests, exactly one cat.
    expect(host.seatForPeer('alice-peer'), 1);
    expect(host.seatForPeer('bob-peer'), 2);
    expect(host.viewForSeat(0).seats[3].isCat, isTrue);
    expect(host.viewForSeat(0).seats.where((seat) => seat.isCat).length, 1);

    final events = <RecordedEvent>[];
    var didLeave = false;
    var bobMessagesAtLeave = 0;
    var illegalNextRoundProbed = false;
    var unknownCommandProbed = false;
    var outOfTurnProbed = false;
    var invalidPlayProbed = false;

    for (var guard = 0; guard < 10000; guard++) {
      final view = host.viewForSeat(0);
      if (view.matchOver) break;

      if (view.roundOver) {
        final command = <String, dynamic>{'command': 'next_round'};
        events.add(RecordedEvent.command(0, command));
        await host.submitCommand(0, command);
        continue;
      }

      if (view.roundStatus == 'trading') {
        var traded = false;
        for (final seat in [0, 1, 2]) {
          if (seat == 2 && didLeave) continue;
          final seatView = switch (seat) {
            0 => view,
            1 => alice.view!,
            _ => bob.view!,
          };
          if (seatView.tradeCardsRequired <= 0) continue;
          final hand = PlayingCard.cardsFromString(seatView.hand);
          final give = hand.take(seatView.tradeCardsRequired).toList();
          final command = <String, dynamic>{
            'command': 'trade',
            'cards': PlayingCard.stringFromCards(give),
          };
          events.add(RecordedEvent.command(seat, command));
          if (seat == 0) {
            await host.submitCommand(0, command);
          } else {
            await (seat == 1 ? alice : bob).sendCommand(command);
          }
          traded = true;
          break;
        }
        if (!traded) {
          throw StateError('trading round stuck with no human to trade');
        }
        continue;
      }

      // A guest disconnects mid-trick: the trick is live (has actions) and
      // the guest still holds cards.
      if (!didLeave &&
          view.roundsCompleted >= 1 &&
          view.roundStatus == 'playing' &&
          !view.roundOver &&
          view.trickActions.isNotEmpty &&
          view.handCounts[2] > 0) {
        didLeave = true;
        bobMessagesAtLeave = bob.stateMessages.length;
        events.add(RecordedEvent.leave('bob-peer'));
        await host.replaceDisconnectedPeerWithCat('bob-peer');
        continue;
      }

      final before = matchSnapshot(host);

      // Illegal commands from a guest are rejected and change nothing.
      if (!illegalNextRoundProbed && view.currentPlayer == 0) {
        illegalNextRoundProbed = true;
        await alice.sendCommand({'command': 'next_round'});
        expect(alice.errors, hasLength(1));
        expect(alice.errors.single, contains('Only the host advances rounds'));
        expect(matchSnapshot(host), before);
        continue;
      }
      if (!unknownCommandProbed && view.currentPlayer == 0) {
        unknownCommandProbed = true;
        await bob.sendCommand({'command': 'drop_game'});
        expect(bob.errors, hasLength(1));
        expect(bob.errors.single, contains('Unknown game command'));
        expect(matchSnapshot(host), before);
        continue;
      }
      if (!outOfTurnProbed && view.currentPlayer == 0) {
        outOfTurnProbed = true;
        final ownCard = PlayingCard.cardsFromString(alice.view!.hand).first;
        await alice.sendCommand({
          'command': 'play',
          'cards': PlayingCard.stringFromCards([ownCard]),
        });
        expect(alice.errors.last, contains('turn'));
        expect(matchSnapshot(host), before);
        continue;
      }
      if (!invalidPlayProbed &&
          view.currentPlayer == 1 &&
          alice.view!.legalPlays.isNotEmpty) {
        // A card Alice holds but that the trick forbids.
        final forbidden = PlayingCard
            .cardsFromString(alice.view!.hand)
            .where((c) => !alice.view!
                .legalPlays
                .contains(PlayingCard.stringFromCards([c])))
            .toList();
        if (forbidden.isNotEmpty) {
          invalidPlayProbed = true;
          await alice.sendCommand({
            'command': 'play',
            'cards': PlayingCard.stringFromCards([forbidden.first]),
          });
          expect(alice.errors.last, contains('Invalid play'));
          expect(matchSnapshot(host), before);
          continue;
        }
      }

      final current = view.currentPlayer;
      if (current == 0) {
        final command = view.legalPlays.isNotEmpty
            ? <String, dynamic>{
                'command': 'play',
                'cards': view.legalPlays.first,
              }
            : <String, dynamic>{'command': 'pass'};
        if (command['command'] == 'pass') expect(view.canPass, isTrue);
        events.add(RecordedEvent.command(0, command));
        await host.submitCommand(0, command);
        continue;
      }
      if (current == 1) {
        final guestView = alice.view!;
        expect(guestView.currentPlayer, 1);
        final command = guestView.legalPlays.isNotEmpty
            ? <String, dynamic>{
                'command': 'play',
                'cards': guestView.legalPlays.first,
              }
            : <String, dynamic>{'command': 'pass'};
        if (command['command'] == 'pass') expect(guestView.canPass, isTrue);
        events.add(RecordedEvent.command(1, command));
        await alice.sendCommand(command);
        continue;
      }
      if (current == 2 && host.seatForPeer('bob-peer') != null) {
        final guestView = bob.view!;
        expect(guestView.currentPlayer, 2);
        final command = guestView.legalPlays.isNotEmpty
            ? <String, dynamic>{
                'command': 'play',
                'cards': guestView.legalPlays.first,
              }
            : <String, dynamic>{'command': 'pass'};
        if (command['command'] == 'pass') expect(guestView.canPass, isTrue);
        events.add(RecordedEvent.command(2, command));
        await bob.sendCommand(command);
        continue;
      }
      throw StateError('seat $current should have advanced on its own');
    }

    // Every probe actually ran inside the match.
    expect(illegalNextRoundProbed, isTrue);
    expect(unknownCommandProbed, isTrue);
    expect(outOfTurnProbed, isTrue);
    expect(invalidPlayProbed, isTrue);

    // The match finished with the real rules.
    final finalView = host.viewForSeat(0);
    expect(privacyViolations, isEmpty);
    expect(finalView.matchOver, isTrue);
    expect(finalView.roundOver, isTrue);
    expect(finalView.totalRounds, matchRounds);
    expect(host.match.roundsCompleted, matchRounds);
    expect(finalView.winningSeats, isNotEmpty);
    expect(finalView.scores, host.match.scores);
    expect(host.match.scores, hasLength(4));

    // Mid-trick takeover: Bob held cards when he left, and the cat finished
    // playing his seat; Bob receives nothing more, Alice keeps receiving.
    expect(didLeave, isTrue);
    expect(host.seatForPeer('bob-peer'), isNull);
    expect(finalView.seats[2].isCat, isTrue);
    expect(finalView.handCounts[2], 0);
    expect(bob.stateMessages.length, bobMessagesAtLeave);
    expect(alice.stateMessages.length, greaterThan(bobMessagesAtLeave));
    expect(
      transport.sent
          .where((m) => m.$1 == 'bob-peer')
          .map((m) => m.$2['type'] as String)
          .toSet(),
      {'game_state', 'game_error'},
    );

    // f261 groundwork: Alice ('alice-peer' < 'bob-peer') is the lowest human
    // guest, hence the elected successor, and she alone is fed the canonical
    // snapshots, with strictly increasing seqs (no duplicate, no decrease).
    // Bob gets none before his leave and none as a cat.
    expect(alice.snapshotSeqs, isNotEmpty);
    for (var i = 1; i < alice.snapshotSeqs.length; i++) {
      expect(alice.snapshotSeqs[i], greaterThan(alice.snapshotSeqs[i - 1]));
    }
    expect(bob.snapshotSeqs, isEmpty);

    // Guests were active: each received many filtered views, each for its own
    // seat only (privacy was verified on every delivery above).
    expect(alice.stateMessages.length, greaterThan(5));
    expect(bob.stateMessages.length, greaterThan(2));
    for (final aliceView in alice.stateMessages) {
      expect(aliceView.localSeat, 1);
    }
    for (final bobView in bob.stateMessages) {
      expect(bobView.localSeat, 2);
    }

    // The same moves replay on a fresh local match with the same seed and
    // reproduce the final scores exactly.
    final replay = ScumNetworkHost(
        catTurnDelay: Duration.zero,
      humans: humans,
      transport: InMemoryScumTransport(),
      random: Random(matchSeed),
      numRounds: matchRounds,
    );
    await replay.broadcast();
    for (final event in events) {
      if (event.peerId != null) {
        await replay.replaceDisconnectedPeerWithCat(event.peerId!);
      } else {
        await replay.submitCommand(event.seat!, Map.from(event.command!));
      }
    }
    final replayView = replay.viewForSeat(0);
    expect(replayView.matchOver, isTrue);
    expect(replay.match.roundsCompleted, host.match.roundsCompleted);
    expect(replay.match.scores, host.match.scores);
    expect(replayView.winningSeats, finalView.winningSeats);
    expect(replayView.handCounts, finalView.handCounts);
  });
}
