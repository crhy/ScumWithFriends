import 'dart:async';
import 'dart:convert';

import 'package:dart_nostr/dart_nostr.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:scum_with_friends/main.dart';
import 'package:scum_with_friends/online/discover.dart';
import 'package:scum_with_friends/online/identity.dart';
import 'package:scum_with_friends/online/signaling_client.dart';

/// A DiscoverSession that never touches the network: the searching screen
/// is about its status feed and Cancel button, not matchmaking.
class FakeDiscoverSession extends DiscoverSession {
  final _statusFeed = StreamController<DiscoverStatus>.broadcast();
  final _outcomeFeed = Completer<DiscoverOutcome>();
  bool _done = false;

  FakeDiscoverSession()
    : super(
        signaling: SignalingClient(
          identity: ScumIdentity(
            keys: NostrKeyPairs.generate(),
            displayName: 'Me',
          ),
          relays: const [],
        ),
        displayName: 'Me',
      );

  @override
  Stream<DiscoverStatus> get status => _statusFeed.stream;

  @override
  Future<DiscoverOutcome> get outcome => _outcomeFeed.future;

  @override
  Future<void> start() async {}

  @override
  Future<void> cancel() async => _done = true;

  @override
  Future<void> close() async {
    if (!_statusFeed.isClosed) await _statusFeed.close();
  }

  @override
  bool get isDone => _done;

  void emitFound(int playersFound) {
    if (!_statusFeed.isClosed) {
      _statusFeed.add(DiscoverStatus(playersFound: playersFound));
    }
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('the start screen offers Discover next to Play with Cats',
      (tester) async {
    await tester.pumpWidget(const ScumWithFriendsApp());
    await tester.pumpAndSettle();

    expect(find.text('Play with Cats'), findsOneWidget);
    expect(find.text('Discover'), findsOneWidget);
  });

  testWidgets('the start screen offers Friends and opens the friends list',
      (tester) async {
    SharedPreferences.setMockInitialValues({
      'friendsListV1': jsonEncode([
        {
          'pubkey': 'aabbcc',
          'name': 'Greet',
          'lastPlayedAt': '2026-11-01T12:00:00.000',
        },
      ]),
    });
    await tester.pumpWidget(const ScumWithFriendsApp());
    await tester.pumpAndSettle();

    expect(find.text('Friends'), findsOneWidget);

    await tester.ensureVisible(find.text('Friends'));
    await tester.tap(find.text('Friends'));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('friends_sheet_title')), findsOneWidget);
    expect(find.text('Greet'), findsOneWidget);
    // No room is open from the start screen, so there is no Invite button.
    expect(find.byTooltip('Invite'), findsNothing);
  });

  testWidgets('the footer says voice and video ride encrypted peer-to-peer media',
      (tester) async {
    await tester.pumpWidget(const ScumWithFriendsApp());
    await tester.pumpAndSettle();

    expect(
      find.textContaining(
        'Voice and video use encrypted WebRTC, peer to peer, no account.',
      ),
      findsOneWidget,
    );
    expect(find.textContaining('Online voice uses'), findsNothing);
  });

  testWidgets('the searching screen counts players found and offers Cancel',
      (tester) async {
    final session = FakeDiscoverSession();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: Text('home')),
        routes: {
          '/discover': (context) =>
              DiscoverPage(sessionFactory: () async => session),
        },
      ),
    );
    Navigator.of(
      tester.element(find.text('home')),
    ).pushNamed('/discover');
    await tester.pump();
    await tester.pump();

    expect(find.text('Searching for a game...'), findsOneWidget);
    expect(find.text('No players found yet.'), findsOneWidget);
    expect(find.byKey(Key('discover_cancel')), findsOneWidget);

    session.emitFound(2);
    await tester.pump();
    expect(find.text('2 players found'), findsOneWidget);

    session.emitFound(3);
    await tester.pump();
    expect(find.text('3 players found'), findsOneWidget);

    await tester.tap(find.byKey(Key('discover_cancel')));
    await tester.pumpAndSettle();
    expect(find.text('Searching for a game...'), findsNothing);
    expect(find.text('home'), findsOneWidget);

    expect(session.isDone, isTrue, reason: 'Cancel leaves matchmaking');
  });
}
