import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:scum_with_friends/cards/card.dart';
import 'package:scum_with_friends/online/online_lobby.dart';
import 'package:scum_with_friends/online/scum_network.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Records what the host broadcasts to each peer.
class CapturedSend {
  final List<(String peerId, Map<String, dynamic> message)> outbox = [];

  Future<bool> call(String peerId, Map<String, dynamic> message) async {
    outbox.add((peerId, message));
    return true;
  }

  List<Map<String, dynamic>> to(String peerId) =>
      [for (final entry in outbox) if (entry.$1 == peerId) entry.$2];

  /// The seat view the host last sent to [peerId].
  OnlineScumView lastViewTo(String peerId) {
    final states = to(peerId).where((m) => m['type'] == 'game_state');
    return OnlineScumView.fromJson(
      Map<String, dynamic>.from(states.last['view'] as Map),
    );
  }
}

Future<void> playLegal(ScumNetworkHost host, int seat) async {
  final view = host.viewForSeat(seat);
  if (view.legalPlays.isNotEmpty) {
    await host.submitCommand(seat, {
      'command': 'play',
      'cards': view.legalPlays.first,
    });
  } else {
    await host.submitCommand(seat, {'command': 'pass'});
  }
}

Future<void> driveMatch(ScumNetworkHost host, {List<int> guestSeats = const []}) async {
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
    if (guestSeats.contains(view.currentPlayer)) {
      await playLegal(host, view.currentPlayer);
      continue;
    }
    throw StateError('seat ${view.currentPlayer} should have advanced on its own');
  }
  throw StateError('driveMatch safety limit exceeded.');
}

ScumNetworkHost _host({
  required CapturedSend send,
  Duration? graceWindow,
}) => ScumNetworkHost(
        catTurnDelay: Duration.zero,
  humans: const [
    HumanPlayer('host-peer', 'Host'),
    HumanPlayer('guest-peer', 'Guest'),
    HumanPlayer('other-peer', 'Other'),
  ],
  sendToPeer: send.call,
  random: Random(7),
  numRounds: 1,
  graceWindow: graceWindow,
);

OnlineScumView _table({bool guestAway = false}) => OnlineScumView.fromJson({
  'localSeat': 0,
  'seats': [
    {'seat': 0, 'name': 'Me', 'peerId': 'p0', 'isCat': false, 'catImageIndex': 0},
    {
      'seat': 1,
      'name': 'Jo',
      'peerId': 'p1',
      'isCat': false,
      'catImageIndex': 1,
      'away': guestAway,
    },
    {'seat': 2, 'name': 'Mochi', 'peerId': null, 'isCat': true, 'catImageIndex': 2},
    {'seat': 3, 'name': 'Pixel', 'peerId': null, 'isCat': true, 'catImageIndex': 3},
  ],
  'scores': [0, 0, 0, 0],
  'roundsCompleted': 0,
  'totalRounds': 1,
  'firstRound': true,
  'roundStatus': 'playing',
  'roundOver': false,
  'matchOver': false,
  'currentPlayer': 0,
  'handCounts': [5, 5, 5, 5],
  'finishPositions': [null, null, null, null],
  'hand': '3S 4S 5S 6S 7S',
  'receivedCards': '',
  'role': 'Citizen',
  'roleNames': ['Citizen', 'Citizen', 'Citizen', 'Citizen'],
  'tradeCardsRequired': 0,
  'legalPlays': [],
  'canPass': false,
  'trickActions': [],
  'winningSeats': [],
});

void main() {
  test('seatGrace keeps a dropped friend in their seat for 45 seconds', () {
    expect(ScumNetworkHost.seatGrace, const Duration(seconds: 45));
  });

  test('disconnect: the seat shows away, keeps its mapping and its hand', () async {
    final send = CapturedSend();
    final host = _host(send: send);
    addTearDown(host.close);

    final handBefore = host.viewForSeat(1).hand;
    final roundBefore = host.match.currentRound;
    final roundHand = [...roundBefore.players[1].hand];

    await host.markPeerAway('guest-peer');

    // Still their seat: never a cat, never removed from the room.
    expect(host.seatForPeer('guest-peer'), 1);
    expect(host.seatIsAway('guest-peer'), isTrue);
    expect(host.seats[1].isCat, isFalse);
    expect(host.seats[1].away, isTrue);
    expect(host.seats[1].peerId, 'guest-peer');
    expect(host.seats[1].name, 'Guest');

    // Their hand survived untouched.
    expect(host.viewForSeat(1).hand, handBefore);
    expect(host.match.currentRound.players[1].hand, roundHand);

    // The other seat is told the friend is away, and the view carries the flag
    // all the way through the JSON round trip.
    final otherView = send.lastViewTo('other-peer');
    expect(otherView.seats[1].away, isTrue);
    expect(otherView.seats[1].name, 'Guest');
    expect(otherView.handCounts[1], handBefore.split(' ').length);
    expect(
      OnlineScumView.fromJson(otherView.toJson()).seats[1].away,
      isTrue,
    );

    // A seat that never dropped is not away.
    expect(host.seatIsAway('other-peer'), isFalse);
    expect(host.viewForSeat(0).seats[2].away, isFalse);
  });

  test('rejoin inside the window: the same peerId reclaims the same seat',
      () async {
    final send = CapturedSend();
    final host = _host(send: send);
    addTearDown(host.close);

    final handBefore = host.viewForSeat(1).hand;
    await host.markPeerAway('guest-peer');
    final awayView = send.lastViewTo('other-peer');
    expect(awayView.seats[1].away, isTrue);

    expect(await host.resumeSeat('guest-peer'), isTrue);

    // Same seat number, same hand, away cleared, no cat in sight.
    expect(host.seatForPeer('guest-peer'), 1);
    expect(host.seatIsAway('guest-peer'), isFalse);
    expect(host.seats[1].isCat, isFalse);
    expect(host.seats[1].away, isFalse);
    expect(host.viewForSeat(1).hand, handBefore);

    // The other seats see them back and the host resumes their view.
    final backView = send.lastViewTo('other-peer');
    expect(backView.seats[1].away, isFalse);
    expect(host.viewForSeat(0).seats[1].away, isFalse);
    final resumed = send.lastViewTo('guest-peer');
    expect(resumed.localSeat, 1);
    expect(resumed.hand, handBefore);

    // Their seat is playable again.
    final round = host.match.currentRound;
    final current = round.currentPlayerIndex();
    if (current == 1) {
      await playLegal(host, 1);
    }

    // Rejoining a seat that is not waiting out the grace is a plain no-op.
    expect(await host.resumeSeat('other-peer'), isFalse);
    expect(await host.resumeSeat('nobody'), isFalse);
  });

  test('grace expiry: the existing cat takeover runs and the seat is gone',
      () async {
    final send = CapturedSend();
    final host = _host(send: send, graceWindow: const Duration(milliseconds: 20));
    addTearDown(host.close);

    final handBefore = host.viewForSeat(0).handCounts[1];
    await host.markPeerAway('guest-peer');
    expect(host.seatIsAway('guest-peer'), isTrue);

    // Wait out the window: the takeover runs on the timer, not on the drop.
    for (var guard = 0; guard < 20 && !host.seats[1].isCat; guard++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }

    expect(host.seats[1].isCat, isTrue);
    expect(host.seats[1].away, isFalse);
    expect(host.seatForPeer('guest-peer'), isNull);
    expect(host.seatIsAway('guest-peer'), isFalse);

    // A late rejoin is a fresh join: the seat is a cat now.
    expect(await host.resumeSeat('guest-peer'), isFalse);
    final viewsBefore = send
        .to('guest-peer')
        .where((m) => m['type'] == 'game_state')
        .length;
    await host.acceptPeerMessage('guest-peer', {
      'type': 'game_command',
      'command': 'play',
      'cards': '3S',
    });
    // Nothing more ever reaches the gone peer.
    expect(
      send.to('guest-peer').where((m) => m['type'] == 'game_state').length,
      viewsBefore,
    );

    // The cat plays the abandoned seat's cards and the match finishes.
    await driveMatch(host, guestSeats: const [2]);
    expect(host.viewForSeat(0).matchOver, isTrue);
    expect(host.viewForSeat(0).handCounts[1], lessThanOrEqualTo(handBefore));
  });

  testWidgets('the online table ghosts an away seat and says so in words',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: OnlineGameBody(
            view: _table(guestAway: true),
            roomCode: 'ABC123',
            gameError: null,
            onCommand: (_) async {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // They still hold the seat: named, badged, and greyed (never colour alone).
    expect(find.text('Jo'), findsOneWidget);
    expect(find.byKey(Key('seat_away-p1')), findsOneWidget);
    expect(find.textContaining('away'), findsOneWidget);
    expect(tester.widget<Text>(find.text('Jo')).style?.color, isNotNull);

    // A connected seat is untouched.
    expect(find.byKey(Key('seat_away-p0')), findsNothing);
    expect(tester.widget<Text>(find.text('Me (you)')).style?.color, isNull);
  });
}
