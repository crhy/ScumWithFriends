import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:scum_with_friends/cards/card.dart';
import 'package:scum_with_friends/online/scum_network.dart';

/// Drives the host seat (and optional guest seat) through a whole match,
/// exactly as the host UI and a joined peer would.
Future<void> driveMatch(
  ScumNetworkHost host, {
  int guestSeat = -1,
}) async {
  for (var guard = 0; guard < 10000; guard++) {
    final view = host.viewForSeat(0);
    if (view.matchOver) return;
    if (view.roundOver) {
      await host.submitCommand(0, {'command': 'next_round'});
      continue;
    }
    if (view.roundStatus == 'trading') {
      if (view.tradeCardsRequired <= 0) {
        throw StateError('Host stuck in trading with nothing to select.');
      }
      final hand = PlayingCard.cardsFromString(view.hand);
      final give = hand.take(view.tradeCardsRequired).toList();
      await host.submitCommand(0, {
        'command': 'trade',
        'cards': PlayingCard.stringFromCards(give),
      });
      continue;
    }
    if (view.currentPlayer == 0) {
      await playLegal(host, 0);
      continue;
    }
    if (guestSeat >= 0 && view.currentPlayer == guestSeat) {
      final guestView = host.viewForSeat(guestSeat);
      if (guestView.tradeCardsRequired > 0) {
        throw StateError('Guest stuck in trading; host view says trading only.');
      }
      await playLegal(host, guestSeat);
      continue;
    }
    throw StateError('seat ${view.currentPlayer} should have advanced on its own');
  }
  throw StateError('driveMatch safety limit exceeded.');
}

Future<void> playLegal(ScumNetworkHost host, int seat) async {
  final view = host.viewForSeat(seat);
  expect(view.currentPlayer, seat);
  if (view.legalPlays.isNotEmpty) {
    await host.submitCommand(seat, {
      'command': 'play',
      'cards': view.legalPlays.first,
    });
  } else {
    expect(view.canPass, isTrue);
    await host.submitCommand(seat, {'command': 'pass'});
  }
}

class CapturedSend {
  final List<(String peerId, Map<String, dynamic> message)> outbox = [];

  Future<bool> call(String peerId, Map<String, dynamic> message) async {
    outbox.add((peerId, message));
    return true;
  }

  List<Map<String, dynamic>> to(String peerId) =>
      [for (final entry in outbox) if (entry.$1 == peerId) entry.$2];
}

void main() {
  test('host-authoritative engine: one human and three cats play two '
      'rounds to the end of the match', () async {
    final send = CapturedSend();
    final host = ScumNetworkHost(
        catTurnDelay: Duration.zero,
      humans: const [HumanPlayer('host-peer', 'Host')],
      sendToPeer: send.call,
      random: Random(11),
      numRounds: 2,
    );

    final firstRound = host.viewForSeat(0);
    expect(firstRound.firstRound, isTrue);
    expect(firstRound.roundStatus, 'playing');
    expect(firstRound.roleNames, everyElement('Citizen'));

    await driveMatch(host);

    final done = host.viewForSeat(0);
    expect(done.matchOver, isTrue);
    expect(done.roundOver, isTrue);
    expect(host.match.roundsCompleted, 2);
    expect(done.winningSeats, isNotEmpty);
    expect(host.match.scores, hasLength(4));
    expect(done.scores, host.match.scores);
  });

  test('per-seat views: only the local hand, counts and trick for everyone',
      () async {
    final send = CapturedSend();
    final host = ScumNetworkHost(
        catTurnDelay: Duration.zero,
      humans: const [
        HumanPlayer('host-peer', 'Host'),
        HumanPlayer('guest-peer', 'Guest'),
      ],
      sendToPeer: send.call,
      random: Random(5),
    );

    final round = host.match.currentRound;
    final hostView = host.viewForSeat(0);
    final guestView = host.viewForSeat(1);

    expect(hostView.localSeat, 0);
    expect(guestView.localSeat, 1);
    expect(hostView.hand, isNotEmpty);
    expect(guestView.hand, isNotEmpty);

    final hostCards = PlayingCard.cardsFromString(hostView.hand)
        .map((c) => PlayingCard.stringFromCards([c]))
        .toSet();
    final guestCards = PlayingCard.cardsFromString(guestView.hand)
        .map((c) => PlayingCard.stringFromCards([c]))
        .toSet();
    expect(hostCards.intersection(guestCards), isEmpty);

    for (var seat = 0; seat < 4; seat++) {
      expect(hostView.handCounts[seat], round.players[seat].hand.length);
      expect(guestView.handCounts[seat], round.players[seat].hand.length);
    }

    final current = round.currentPlayerIndex();
    expect(current, anyOf(0, 1));
    if (current == 0) {
      expect(hostView.legalPlays, isNotEmpty);
      expect(guestView.legalPlays, isEmpty);
      expect(guestView.canPass, isFalse);
    } else {
      expect(guestView.legalPlays, isNotEmpty);
      expect(hostView.legalPlays, isEmpty);
    }

    final roundTrip = OnlineScumView.fromJson(guestView.toJson());
    expect(roundTrip.localSeat, 1);
    expect(roundTrip.hand, guestView.hand);
    expect(roundTrip.handCounts, guestView.handCounts);
    expect(roundTrip.seats, hasLength(4));
    expect(roundTrip.roleNames, guestView.roleNames);
  });

  test('host authority: rejects out-of-turn and unknown guest commands',
      () async {
    final send = CapturedSend();
    final host = ScumNetworkHost(
        catTurnDelay: Duration.zero,
      humans: const [
        HumanPlayer('host-peer', 'Host'),
        HumanPlayer('guest-peer', 'Guest'),
      ],
      sendToPeer: send.call,
      random: Random(13),
    );

    // Unknown peers are ignored completely.
    await host.acceptPeerMessage('nobody', {
      'type': 'game_command',
      'command': 'pass',
    });
    expect(send.outbox, isEmpty);

    // The guest may never advance rounds mid-round.
    await host.acceptPeerMessage('guest-peer', {
      'type': 'game_command',
      'protocolVersion': ScumNetworkHost.protocolVersion,
      'command': 'next_round',
    });
    var errors = send.to('guest-peer');
    expect(errors, hasLength(1));
    expect(errors.single['type'], 'game_error');
    expect(errors.single['message'], contains('Only the host advances rounds'));

    // Unknown command types are rejected with a game_error.
    await host.acceptPeerMessage('guest-peer', {
      'type': 'game_command',
      'protocolVersion': ScumNetworkHost.protocolVersion,
      'command': 'drop_game',
    });
    errors = send.to('guest-peer');
    expect(errors.last['type'], 'game_error');
    expect(errors.last['message'], contains('Unknown game command'));

    // If the guest has the turn, play until someone else takes it.
    for (var guard = 0;
        guard < 20 && host.match.currentRound.currentPlayerIndex() == 1;
        guard++) {
      await playLegal(host, 1);
    }
    // The guest cannot play when it is not their turn.
    expect(host.match.currentRound.currentPlayerIndex(), isNot(1));
    await host.acceptPeerMessage('guest-peer', {
      'type': 'game_command',
      'protocolVersion': ScumNetworkHost.protocolVersion,
      'command': 'play',
      'cards': '3S',
    });
    errors = send.to('guest-peer');
    expect(errors.last['type'], 'game_error');
    expect(errors.last['message'], contains('turn'));

    // Host-side errors never crash the host: it gets its own view back.
    final localViews = <OnlineScumView>[];
    final subscription = host.localViews.listen(localViews.add);
    addTearDown(subscription.cancel);
    for (var guard = 0;
        guard < 20 && host.match.currentRound.currentPlayerIndex() != 0;
        guard++) {
      final current = host.match.currentRound.currentPlayerIndex();
      if (current != 1) {
        throw StateError('seat $current should have advanced on its own');
      }
      await playLegal(host, 1);
    }
    expect(host.match.currentRound.currentPlayerIndex(), 0);
    final handCountsBefore = host.viewForSeat(1).handCounts;
    await host.submitCommand(0, {'command': 'next_round'});
    expect(localViews, hasLength(1));
    expect(host.viewForSeat(1).handCounts, handCountsBefore);
  });

  test('a guest that plays its turn receives filtered game_state updates',
      () async {
    final send = CapturedSend();
    final host = ScumNetworkHost(
        catTurnDelay: Duration.zero,
      humans: const [
        HumanPlayer('host-peer', 'Host'),
        HumanPlayer('guest-peer', 'Guest'),
      ],
      sendToPeer: send.call,
      random: Random(17),
    );

    // Bring the turn to the guest seat.
    for (var guard = 0;
        guard < 20 && host.match.currentRound.currentPlayerIndex() != 1;
        guard++) {
      final current = host.match.currentRound.currentPlayerIndex();
      if (current != 0) {
        throw StateError('seat $current should have advanced on its own');
      }
      await playLegal(host, 0);
    }
    expect(host.match.currentRound.currentPlayerIndex(), 1);

    final guestView = host.viewForSeat(1);
    expect(guestView.legalPlays, isNotEmpty);
    await host.acceptPeerMessage('guest-peer', {
      'type': 'game_command',
      'protocolVersion': ScumNetworkHost.protocolVersion,
      'command': 'play',
      'cards': guestView.legalPlays.first,
    });

    final states = send.to('guest-peer').where((m) => m['type'] == 'game_state');
    expect(states, isNotEmpty);
    final lastView = OnlineScumView.fromJson(
      Map<String, dynamic>.from(states.last['view'] as Map),
    );
    final played = PlayingCard.cardsFromString(guestView.legalPlays.first);
    expect(lastView.localSeat, 1);
    expect(lastView.handCounts[1], guestView.handCounts[1] - played.length);
    final remaining = PlayingCard.cardsFromString(lastView.hand);
    for (final card in played) {
      expect(remaining.contains(card), isFalse);
    }
  });

  test('cat takeover: a disconnected guest becomes a cat that plays on',
      () async {
    final send = CapturedSend();
    final host = ScumNetworkHost(
        catTurnDelay: Duration.zero,
      humans: const [
        HumanPlayer('host-peer', 'Host'),
        HumanPlayer('guest-peer', 'Guest'),
      ],
      sendToPeer: send.call,
      random: Random(23),
      numRounds: 1,
    );

    expect(host.seatForPeer('guest-peer'), 1);
    expect(host.seats[1].isCat, isFalse);

    final handBefore = host.viewForSeat(0).handCounts[1];
    await host.replaceDisconnectedPeerWithCat('guest-peer');

    expect(host.seatForPeer('guest-peer'), isNull);
    expect(host.seats[1].isCat, isTrue);
    expect(host.seats[1].peerId, isNull);

    // Commands from the gone peer are ignored and never broadcast to it.
    await host.acceptPeerMessage('guest-peer', {
      'type': 'game_command',
      'command': 'play',
      'cards': '3S',
    });
    expect(send.to('guest-peer'), isEmpty);

    await driveMatch(host);

    expect(host.viewForSeat(0).matchOver, isTrue);
    // The cat played the abandoned seat's cards.
    expect(host.viewForSeat(0).handCounts[1] < handBefore, isTrue);
    expect(send.to('guest-peer'), isEmpty);
  });
}
