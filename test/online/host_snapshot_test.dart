import 'dart:convert';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:scum_with_friends/online/host_snapshot.dart';
import 'package:scum_with_friends/online/scum_network.dart';
import 'package:scum_with_friends/online/scum_transport.dart';
import 'package:scum_with_friends/scum/scum.dart';

/// A peerId IS the install's 64-char hex pubkey: pad one letter into a full
/// pubkey so the hex order is trivial to see (ana < bert < host < zoe).
String pk(String first) => first * 64;

final hostPk = pk('h');
final anaPk = pk('a');
final bertPk = pk('b');
final zoePk = pk('z');

List<Map<String, dynamic>> snapshotsTo(
  InMemoryScumTransport transport,
  String peerId,
) => [
  for (final (target, message) in transport.sent)
    if (target == peerId && message['type'] == 'host_snapshot') message,
];

int snapshotCount(InMemoryScumTransport transport) => transport.sent
    .where((m) => m.$2['type'] == 'host_snapshot')
    .length;

/// The real host over the real in-memory transport: every human guest has an
/// in-process receiver, cats have nothing.
ScumNetworkHost startHost(
  InMemoryScumTransport transport,
  List<HumanPlayer> humans,
) {
  final host = ScumNetworkHost(
        catTurnDelay: Duration.zero,
    humans: humans,
    transport: transport,
    random: Random(7),
    numRounds: 1,
  );
  addTearDown(host.close);
  for (final human in humans.skip(1)) {
    transport.registerPeer(human.peerId, (_) {});
  }
  return host;
}

/// Drives the host seat (and an optional guest seat) through the match the
/// way the host UI would, broadcasting - and snapshotting - on every applied
/// command; cats advance on their own. Stops when [until] says so.
Future<void> drive(
  ScumNetworkHost host, {
  int guestSeat = -1,
  bool Function()? until,
}) async {
  for (var guard = 0; guard < 10000; guard++) {
    if (until != null && until()) return;
    final view = host.viewForSeat(0);
    if (view.matchOver) return;
    if (view.roundOver) {
      await host.submitCommand(0, {'command': 'next_round'});
      continue;
    }
    if (view.roundStatus == 'trading') {
      var acted = false;
      for (final seat in [0, if (guestSeat > 0) guestSeat]) {
        final seatView = host.viewForSeat(seat);
        if (seatView.tradeCardsRequired > 0) {
          await host.submitCommand(seat, {
            'command': 'trade',
            'cards': seatView.hand
                .split(' ')
                .take(seatView.tradeCardsRequired)
                .join(' '),
          });
          acted = true;
          break;
        }
      }
      if (!acted) return;
      continue;
    }
    final current = view.currentPlayer;
    if (current != 0 && current != guestSeat) return;
    final seatView = current == 0 ? view : host.viewForSeat(current);
    if (seatView.legalPlays.isNotEmpty) {
      await host.submitCommand(current, {
        'command': 'play',
        'cards': seatView.legalPlays.first,
      });
    } else if (seatView.canPass) {
      await host.submitCommand(current, {'command': 'pass'});
    } else {
      return;
    }
  }
}

void main() {
  test('electedSuccessor: lowest hex pubkey, never the host, no coordination',
      () {
    expect(electedSuccessor(hostPk, [bertPk, anaPk, zoePk]), anaPk);
    // The host seat is never its own successor.
    expect(electedSuccessor(anaPk, [anaPk, bertPk]), bertPk);
    // No human guest: nobody to hand the room to.
    expect(electedSuccessor(hostPk, const []), isNull);
    // Deterministic on every device: same players, same answer, whatever
    // order they were seen in.
    expect(
      electedSuccessor(hostPk, [zoePk, bertPk, anaPk]),
      electedSuccessor(hostPk, [anaPk, bertPk, zoePk]),
    );
  });

  test('buildSnapshot: exactly the host_snapshot wire shape', () {
    final host = startHost(
      InMemoryScumTransport(),
      [HumanPlayer(hostPk, 'Host'), HumanPlayer(anaPk, 'Ana')],
    );
    final snap = buildSnapshot(hostPk, 4, host.match);
    expect(snap['type'], 'host_snapshot');
    expect(snap['protocolVersion'], ScumNetworkHost.protocolVersion);
    expect(snap['seq'], 4);
    expect(snap['from'], hostPk);
    expect(snap['match'], host.match.toJson());
  });

  test('validateSnapshot: type, version, from and the f252 seq rule', () {
    final host = startHost(
      InMemoryScumTransport(),
      [HumanPlayer(hostPk, 'Host'), HumanPlayer(anaPk, 'Ana')],
    );
    final snap = buildSnapshot(hostPk, 5, host.match);
    expect(validateSnapshot(snap, hostPk, null), isTrue);
    expect(validateSnapshot(snap, hostPk, 4), isTrue);

    // Wrong type, foreign from and a foreign protocol version are rejected.
    expect(validateSnapshot({...snap, 'type': 'game_state'}, hostPk, null), isFalse);
    expect(
      validateSnapshot({...snap, 'protocolVersion': 2}, hostPk, null),
      isFalse,
    );
    expect(validateSnapshot(snap, bertPk, null), isFalse);
    expect(validateSnapshot({...snap, 'from': bertPk}, hostPk, null), isFalse);

    // Strictly greater seq, the f252 replay/out-of-order rule verbatim:
    // a duplicate, a lower seq and a non-int seq are all dropped.
    expect(validateSnapshot(snap, hostPk, 5), isFalse);
    expect(validateSnapshot(snap, hostPk, 6), isFalse);
    expect(validateSnapshot({...snap, 'seq': '5'}, hostPk, null), isFalse);
    expect(validateSnapshot({...snap, 'seq': 6}, hostPk, 5), isTrue);
  });

  test('host: the snapshot goes ONLY to the elected lowest human guest',
      () async {
    final transport = InMemoryScumTransport();
    final host = startHost(
      transport,
      [
        HumanPlayer(hostPk, 'Host'),
        HumanPlayer(bertPk, 'Bert'),
        HumanPlayer(anaPk, 'Ana'),
      ],
    );
    await host.broadcast();

    expect(snapshotsTo(transport, anaPk), hasLength(1));
    expect(snapshotsTo(transport, bertPk), isEmpty);
    final snap = snapshotsTo(transport, anaPk).single;
    expect(snap['from'], hostPk);
    expect(snap['seq'], 1);
    expect(snap['protocolVersion'], ScumNetworkHost.protocolVersion);
    expect(
      (snap['match'] as Map<String, dynamic>)['scores'],
      host.match.scores,
    );
    // Ordinary guests still get their filtered views, nothing canonical.
    final states = transport.sent.where((m) => m.$2['type'] == 'game_state');
    expect(states.map((m) => m.$1).toSet(), {bertPk, anaPk});
  });

  test('cats are never elected; a host with no human guests sends nothing',
      () async {
    // One human guest among cats: the human is the successor.
    final transport = InMemoryScumTransport();
    final host = startHost(
      transport,
      [HumanPlayer(hostPk, 'Host'), HumanPlayer(anaPk, 'Ana')],
    );
    await host.broadcast();
    expect(snapshotCount(transport), 1);
    expect(snapshotsTo(transport, anaPk), hasLength(1));

    // Host alone with three cats: no human guest, no snapshot at all.
    final solo = InMemoryScumTransport();
    final soloHost = startHost(solo, [HumanPlayer(hostPk, 'Host')]);
    await soloHost.broadcast();
    expect(snapshotCount(solo), 0);
  });

  test('a join/leave re-elects: the next lowest human takes over', () async {
    final transport = InMemoryScumTransport();
    final host = startHost(
      transport,
      [
        HumanPlayer(hostPk, 'Host'),
        HumanPlayer(bertPk, 'Bert'),
        HumanPlayer(anaPk, 'Ana'),
      ],
    );
    await host.broadcast();
    expect(snapshotsTo(transport, anaPk), hasLength(1));

    // Ana leaves (the seat is gone, a cat sits there now): Bert is elected.
    await host.replaceDisconnectedPeerWithCat(anaPk);
    expect(snapshotsTo(transport, anaPk), hasLength(1));
    expect(snapshotsTo(transport, bertPk), hasLength(1));
    expect(snapshotsTo(transport, bertPk).single['seq'], 2);
  });

  test('snapshot seqs strictly increase across re-election', () async {
    final transport = InMemoryScumTransport();
    final host = startHost(
      transport,
      [
        HumanPlayer(hostPk, 'Host'),
        HumanPlayer(bertPk, 'Bert'),
        HumanPlayer(anaPk, 'Ana'),
      ],
    );
    await host.broadcast();
    await drive(host, guestSeat: 1);
    await host.replaceDisconnectedPeerWithCat(anaPk);
    await host.broadcast();

    final seqs = [
      for (final (_, message) in transport.sent)
        if (message['type'] == 'host_snapshot') message['seq'] as int,
    ];
    expect(seqs.length, greaterThan(3));
    for (var i = 1; i < seqs.length; i++) {
      expect(seqs[i], greaterThan(seqs[i - 1]));
    }
  });

  test('guest side: duplicates, lowers and fakes are all dropped', () {
    final host = startHost(
      InMemoryScumTransport(),
      [HumanPlayer(hostPk, 'Host'), HumanPlayer(anaPk, 'Ana')],
    );
    final snap = buildSnapshot(hostPk, 5, host.match);
    int? lastSeq;
    Map<String, dynamic>? stored;
    // Exactly what the lobby host_snapshot case does on the game channel.
    void receive(Map<String, dynamic> message) {
      if (validateSnapshot(message, hostPk, lastSeq)) {
        stored = message;
        lastSeq = message['seq'] as int;
      }
    }

    receive(snap);
    expect(stored, isNotNull);
    expect(lastSeq, 5);
    receive(snap); // duplicate: dropped
    receive({...snap, 'seq': 4}); // lower: dropped
    receive({...snap, 'type': 'game_state'}); // wrong type: dropped
    receive({...snap, 'protocolVersion': 2}); // foreign version: dropped
    receive({...snap, 'from': bertPk}); // foreign from: dropped
    expect(lastSeq, 5);
    receive({...snap, 'seq': 6});
    expect(lastSeq, 6);
  });

  test('the stored snapshot round-trips through ScumMatch.fromJson', () async {
    final transport = InMemoryScumTransport();
    final host = startHost(
      transport,
      [HumanPlayer(hostPk, 'Host'), HumanPlayer(anaPk, 'Ana')],
    );
    // Drive into real state: the successor must have received snapshots.
    await drive(
      host,
      guestSeat: 1,
      until: () => snapshotsTo(transport, anaPk).length >= 3,
    );
    final snaps = snapshotsTo(transport, anaPk);
    expect(snaps, isNotEmpty);
    final snap = snaps.last;

    // The successor keeps the canonical match: scores, round count and the
    // current round state come back identical. The successor's own rng
    // carries on dealing; no rng state travels.
    final restored = ScumMatch.fromJson(
      Map<String, dynamic>.from(snap['match'] as Map),
      Random(9),
    );
    expect(restored.scores, host.match.scores);
    expect(
      restored.previousRounds.length,
      host.match.previousRounds.length,
    );
    expect(
      jsonEncode(restored.currentRound.toJson()),
      jsonEncode(host.match.currentRound.toJson()),
    );
  });
}
