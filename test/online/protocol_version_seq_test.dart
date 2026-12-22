import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:scum_with_friends/cards/card.dart';
import 'package:scum_with_friends/online/scum_network.dart';

/// Records what the host sends to each peer so a test can tell "the command
/// was dropped before the engine saw it" (no reply at all) from "the engine
/// rejected it" (a game_error).
class Recorder {
  final List<(String peerId, Map<String, dynamic> message)> outbox = [];

  Future<bool> call(String peerId, Map<String, dynamic> message) async {
    outbox.add((peerId, message));
    return true;
  }

  List<Map<String, dynamic>> to(String peerId) =>
      [for (final entry in outbox) if (entry.$1 == peerId) entry.$2];

  int errorsTo(String peerId) =>
      to(peerId).where((m) => m['type'] == 'game_error').length;

  bool sawVersion(String peerId) =>
      to(peerId).any((m) => m['protocolVersion'] == ScumNetworkHost.protocolVersion);
}

ScumNetworkHost _host(Recorder send) => ScumNetworkHost(
        catTurnDelay: Duration.zero,
  humans: const [
    HumanPlayer('host-peer', 'Host'),
    HumanPlayer('guest-peer', 'Guest'),
  ],
  sendToPeer: send.call,
  random: Random(17),
  numRounds: 1,
);

/// Plays the host seat until the guest seat (1) is the one to move.
Future<void> _advanceToGuest(ScumNetworkHost host) async {
  for (var guard = 0;
      guard < 20 && host.match.currentRound.currentPlayerIndex() != 1;
      guard++) {
    final current = host.match.currentRound.currentPlayerIndex();
    if (current != 0) {
      throw StateError('seat $current should have advanced on its own');
    }
    final view = host.viewForSeat(0);
    if (view.legalPlays.isNotEmpty) {
      await host.submitCommand(0, {
        'command': 'play',
        'cards': view.legalPlays.first,
      });
    } else {
      await host.submitCommand(0, {'command': 'pass'});
    }
  }
  expect(host.match.currentRound.currentPlayerIndex(), 1);
}

void main() {
  test('host outgoing game_state and game_error carry the protocol version',
      () async {
    final send = Recorder();
    final host = _host(send);
    addTearDown(host.close);

    // game_state on the first broadcast.
    await host.broadcast();
    expect(send.sawVersion('guest-peer'), isTrue);

    // game_error carries it too: a wrong-version control below proves the
    // command reached the engine.
    await host.acceptPeerMessage('guest-peer', {
      'type': 'game_command',
      'protocolVersion': ScumNetworkHost.protocolVersion,
      'command': 'drop_game',
    });
    expect(
      send.to('guest-peer').firstWhere((m) => m['type'] == 'game_error'),
      containsPair('protocolVersion', ScumNetworkHost.protocolVersion),
    );
  });

  test('a correctly-versioned, in-order command applies', () async {
    final send = Recorder();
    final host = _host(send);
    addTearDown(host.close);
    await _advanceToGuest(host);

    final view = host.viewForSeat(1);
    expect(view.legalPlays, isNotEmpty);
    final played = PlayingCard.cardsFromString(view.legalPlays.first);
    final before = view.handCounts[1];

    await host.acceptPeerMessage('guest-peer', {
      'type': 'game_command',
      'protocolVersion': ScumNetworkHost.protocolVersion,
      'seq': 1,
      'command': 'play',
      'cards': view.legalPlays.first,
    });

    expect(host.viewForSeat(1).handCounts[1], before - played.length);
    expect(send.errorsTo('guest-peer'), 0);
  });

  test('a missing or wrong protocolVersion is ignored (no reply at all)',
      () async {
    final send = Recorder();
    final host = _host(send);
    addTearDown(host.close);

    // `drop_game` always errors "Unknown game command" if it ever reaches the
    // engine, so a silent host proves the command never got there.
    await host.acceptPeerMessage('guest-peer', {
      'type': 'game_command',
      'command': 'drop_game',
    });
    await host.acceptPeerMessage('guest-peer', {
      'type': 'game_command',
      'protocolVersion': ScumNetworkHost.protocolVersion + 1,
      'command': 'drop_game',
    });
    expect(send.errorsTo('guest-peer'), 0);

    // Positive control: the very same command with the right version does
    // reach the engine and gets a game_error back.
    await host.acceptPeerMessage('guest-peer', {
      'type': 'game_command',
      'protocolVersion': ScumNetworkHost.protocolVersion,
      'command': 'drop_game',
    });
    expect(send.errorsTo('guest-peer'), 1);
  });

  test('a replayed seq (duplicate or lower) applies once', () async {
    final send = Recorder();
    final host = _host(send);
    addTearDown(host.close);
    await _advanceToGuest(host);

    final view = host.viewForSeat(1);
    final played = PlayingCard.cardsFromString(view.legalPlays.first);
    final before = view.handCounts[1];

    final play = {
      'type': 'game_command',
      'protocolVersion': ScumNetworkHost.protocolVersion,
      'command': 'play',
      'cards': view.legalPlays.first,
    };

    // First sight: applied.
    await host.acceptPeerMessage('guest-peer', {...play, 'seq': 1});
    final applied = host.viewForSeat(1).handCounts[1];
    expect(applied, before - played.length);

    // Same seq again: dropped before the engine, so no out-of-turn error and
    // the hand never changes.
    await host.acceptPeerMessage('guest-peer', {...play, 'seq': 1});
    expect(host.viewForSeat(1).handCounts[1], applied);
    expect(send.errorsTo('guest-peer'), 0);

    // A lower seq: same treatment.
    await host.acceptPeerMessage('guest-peer', {...play, 'seq': 0});
    expect(host.viewForSeat(1).handCounts[1], applied);
    expect(send.errorsTo('guest-peer'), 0);

    // A strictly greater seq gets through (here to an out-of-turn error,
    // proving the host is not blanket-dropping this seat's commands).
    await host.acceptPeerMessage('guest-peer', {...play, 'seq': 2});
    expect(send.errorsTo('guest-peer'), greaterThan(0));
  });
}
