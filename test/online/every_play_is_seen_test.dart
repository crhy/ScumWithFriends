import 'dart:math';

import 'package:fake_async/fake_async.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:scum_with_friends/bot_level.dart';
import 'package:scum_with_friends/online/online_cards.dart';
import 'package:scum_with_friends/online/online_lobby.dart';
import 'package:scum_with_friends/online/scum_network.dart';
import 'package:scum_with_friends/online/scum_transport.dart';

/// The plays visible in [view], oldest first.
List<String> table(OnlineScumView view) => [
  for (final a in view.trickActions.isEmpty ? view.lastTrickActions : view.trickActions)
    '${a.player}:${a.cards}',
];

int cardsOut(OnlineScumView view) => 52 - view.handCounts.fold(0, (a, b) => a + b);

Map<String, dynamic> viewJson({
  List<List<Object>> trick = const [],
  List<List<Object>> last = const [],
  bool roundOver = false,
  int localSeat = 0,
  int? hostSeat,
}) {
  List<Map<String, Object>> actions(List<List<Object>> plays) => [
    for (final play in plays) OnlineTrickAction(player: play[0] as int, cards: play[1] as String).toJson().cast(),
  ];
  return {
    'localSeat': localSeat,
    'seats': [
      for (final (i, name) in ['Me', 'Jo', 'Mochi', 'Pixel'].indexed)
        {'seat': i, 'name': name, 'peerId': i < 2 ? 'p$i' : null, 'isCat': i > 1, 'catImageIndex': i},
    ],
    'scores': [0, 0, 0, 0],
    'roundsCompleted': 0,
    'totalRounds': 8,
    'firstRound': true,
    'roundStatus': 'playing',
    'roundOver': roundOver,
    'matchOver': false,
    'currentPlayer': 1,
    'handCounts': [5, 5, 5, 5],
    'finishPositions': [null, null, null, null],
    'hand': '3C',
    'role': 'Citizen',
    'roleNames': ['Citizen', 'Citizen', 'Citizen', 'Citizen'],
    'trickActions': actions(trick),
    'lastTrickActions': actions(last),
    if (hostSeat != null) 'hostSeat': hostSeat,
  };
}

void main() {
  for (final level in [BotLevel.easy, BotLevel.hard]) {
    test('cats on ${level.name} play one at a time and every state is sent', () {
      fakeAsync((async) {
        final transport = InMemoryScumTransport();
        final host = ScumNetworkHost(
          humans: const [HumanPlayer('host', 'Host')],
          transport: transport,
          random: Random(4),
          botLevel: level,
        );
        final views = <OnlineScumView>[];
        final times = <Duration>[];
        host.localViews.listen((view) {
          views.add(view);
          times.add(async.elapsed);
        });
        host.broadcast();
        async.flushMicrotasks();
        expect(views.length, 1, reason: 'nothing happens at once');

        for (var turn = 0; turn < 5000 && !host.match.currentRound.isOver(); turn++) {
          final view = host.viewForSeat(0);
          if (view.currentPlayer == 0) {
            host.submitCommand(0, view.legalPlays.isEmpty || (view.canPass && turn % 3 == 0)
                ? {'command': 'pass'}
                : {'command': 'play', 'cards': view.legalPlays.first});
            async.flushMicrotasks();
          } else {
            async.elapse(const Duration(milliseconds: 100));
          }
        }
        expect(host.match.currentRound.isOver(), isTrue);

        for (var i = 1; i < views.length; i++) {
          final before = table(views[i - 1]), after = table(views[i]);
          final sameTrick = views[i - 1].trickActions.isNotEmpty;
          // Exactly one new action per state: nothing is skipped or batched.
          final added = after.length - (sameTrick ? before.length : 0);
          expect(added, 1, reason: 'state $i: $before -> $after');
          expect(cardsOut(views[i]) - cardsOut(views[i - 1]), lessThanOrEqualTo(4));
          if (views[i - 1].currentPlayer != 0) {
            expect(times[i] - times[i - 1],
                greaterThanOrEqualTo(ScumNetworkHost.defaultCatTurnDelay));
          }
        }
        host.close();
        async.elapse(const Duration(seconds: 5));
      });
    });
  }

  test('a Ruthless cat takes its turn through the search', () async {
    final host = ScumNetworkHost(
      humans: const [HumanPlayer('host', 'Host')],
      transport: InMemoryScumTransport(),
      random: Random(4),
      catTurnDelay: const Duration(milliseconds: 1),
      botLevel: BotLevel.ruthless,
    );
    addTearDown(host.close);
    if (host.viewForSeat(0).currentPlayer == 0) {
      await host.submitCommand(0, {'command': 'play', 'cards': host.viewForSeat(0).legalPlays.first});
    }
    final next = await host.localViews.first.timeout(const Duration(seconds: 20));
    expect(table(next), isNotEmpty);
  });

  Widget body(Map<String, dynamic> json, [void Function(Map<String, dynamic>)? onCommand]) => MaterialApp(
    home: Scaffold(
      body: OnlineGameBody(
        view: OnlineScumView.fromJson(json),
        roomCode: 'ABC123',
        gameError: null,
        onCommand: (command) async => onCommand?.call(command),
      ),
    ),
  );
  Finder face(String token) => find.descendant(
    of: find.byType(CardFan), matching: find.byWidgetPredicate((w) => w is CardFace && w.token == token));

  testWidgets('fast plays queue up on screen, and a won trick stays longer', (tester) async {
    await tester.pumpWidget(body(viewJson()));
    // Three states land in the same instant: a play, the winning ace, the next lead.
    await tester.pumpWidget(body(viewJson(trick: [[1, '5H']])));
    await tester.pumpWidget(body(viewJson(last: [[1, '5H'], [2, 'AS']])));
    await tester.pumpWidget(body(viewJson(trick: [[2, '4D']])));

    expect(face('5H'), findsOneWidget);
    expect(face('AS'), findsNothing);
    await tester.pump(const Duration(milliseconds: 650));
    expect(face('AS'), findsOneWidget);
    expect(find.text('Mochi won the trick'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 1000));
    expect(face('AS'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 600));
    expect(face('AS'), findsNothing);
    expect(face('4D'), findsOneWidget);
    await tester.pumpAndSettle(const Duration(seconds: 2));
  });

  testWidgets('whoever hosts now deals the next round, also after a takeover', (tester) async {
    final commands = <Map<String, dynamic>>[];
    await tester.pumpWidget(body(viewJson(roundOver: true, localSeat: 2, hostSeat: 2), commands.add));
    await tester.tap(find.text('Score Round & Deal Next'));
    expect(commands.single['command'], 'next_round');
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(body(viewJson(roundOver: true, hostSeat: 2)));
    expect(find.textContaining('Waiting for the host'), findsOneWidget);
  });
}
