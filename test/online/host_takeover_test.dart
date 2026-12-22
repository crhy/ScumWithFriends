import 'dart:convert';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:scum_with_friends/online/scum_network.dart';
import 'package:scum_with_friends/online/scum_transport.dart';

/// The host_snapshot_test.dart harness: a peerId IS the install's 64-char
/// hex pubkey, so pad one letter into a full pubkey and the hex order is
/// trivial to see (ana < bert < host < zoe).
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

/// The real host over the real in-memory transport.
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

/// Drives the room's host seat (host.hostSeat) and an optional guest seat
/// through the match the way the host UI would, broadcasting - and
/// snapshotting - on every applied command; cats advance on their own.
/// Stops when [until] says so. Identical to host_snapshot_test's drive for
/// a fresh host (hostSeat == 0), and follows the successor's own seat once
/// a room has been adopted.
Future<void> drive(
  ScumNetworkHost host, {
  int guestSeat = -1,
  bool Function()? until,
}) async {
  final own = host.hostSeat;
  for (var guard = 0; guard < 10000; guard++) {
    if (until != null && until()) return;
    final view = host.viewForSeat(own);
    if (view.matchOver) return;
    if (view.roundOver) {
      await host.submitCommand(own, {'command': 'next_round'});
      continue;
    }
    if (view.roundStatus == 'trading') {
      var acted = false;
      for (final seat in [own, if (guestSeat > 0) guestSeat]) {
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
    if (current != own && current != guestSeat) return;
    final seatView = current == own ? view : host.viewForSeat(current);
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

/// The seats exactly as [peerId] last SAW them on the game channel - the
/// seat list an adopted takeover rebuilds the room from.
List<OnlineSeat> lastSeatsSeenBy(
  InMemoryScumTransport transport,
  String peerId,
) {
  final states = [
    for (final (target, message) in transport.sent)
      if (target == peerId && message['type'] == 'game_state')
        message['view'],
  ];
  return OnlineScumView.fromJson(
    Map<String, dynamic>.from(states.last as Map),
  ).seats;
}

void main() {
  test(
    'successor adoption: the adopted match is the original, seat for seat',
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
      // Drive into real mid-match state; the elected successor (lowest
      // hex = ana) receives the real snapshots.
      await drive(
        host,
        guestSeat: 2,
        until: () => snapshotsTo(transport, anaPk).length >= 3,
      );
      final snaps = snapshotsTo(transport, anaPk);
      expect(snaps, isNotEmpty);
      final snap = snaps.last;
      final seq = snap['seq'] as int;
      final seats = lastSeatsSeenBy(transport, anaPk);
      // Seat indices never move: the successor adopts them as they were.
      expect(seats.map((seat) => seat.seat), [0, 1, 2, 3]);
      expect(seats[0].peerId, hostPk);
      expect(seats[2].peerId, anaPk);

      final adopted = ScumNetworkHost.adopted(
        catTurnDelay: Duration.zero,
        snapshot: snap,
        successorPeerId: anaPk,
        adoptedSeats: seats,
        snapshotSeq: seq,
        transport: transport,
        random: Random(9),
      );
      addTearDown(adopted.close);

      // The successor plays its OWN seat; the mapping survived adoption.
      expect(adopted.hostSeat, 2);
      expect(adopted.seatForPeer(hostPk), 0);
      expect(adopted.seatForPeer(anaPk), 2);

      // The adopted match round-trips identical to the original: scores
      // by seat, rounds completed and the current round state all match,
      // and the successor's own hand survived untouched.
      expect(
        jsonEncode(adopted.match.toJson()),
        jsonEncode(host.match.toJson()),
      );
      expect(adopted.match.roundsCompleted, host.match.roundsCompleted);
      final ownView = adopted.viewForSeat(2);
      expect(ownView.hand, isNotEmpty);
      final roundTrip = OnlineScumView.fromJson(ownView.toJson());
      expect(roundTrip.hand, ownView.hand);
      expect(roundTrip.legalPlays, ownView.legalPlays);

      // The departed host and the unreachable human go through the
      // existing cat machinery.
      await adopted.replaceDisconnectedPeerWithCat(hostPk);
      await adopted.replaceDisconnectedPeerWithCat(bertPk);
      expect(adopted.seats[0].isCat, isTrue);
      expect(adopted.seats[1].isCat, isTrue);
      expect(adopted.seats[2].isCat, isFalse);
      expect(adopted.seatForPeer(hostPk), isNull);
      expect(adopted.seatForPeer(bertPk), isNull);

      // The successor drives its own seat and the adopted match plays on
      // to match end with scores intact.
      await drive(adopted);
      final finalView = adopted.viewForSeat(2);
      expect(finalView.matchOver, isTrue);
      expect(adopted.match.roundsCompleted, adopted.match.rules.numRounds);
      expect(adopted.match.scores, hasLength(4));
      expect(finalView.scores, adopted.match.scores);
      expect(finalView.winningSeats, isNotEmpty);
    },
  );

  test('adopted() refuses anything failing validateSnapshot', () async {
    final transport = InMemoryScumTransport();
    final host = startHost(
      transport,
      [HumanPlayer(hostPk, 'Host'), HumanPlayer(anaPk, 'Ana')],
    );
    await drive(host, guestSeat: 1);
    final snap = snapshotsTo(transport, anaPk).last;
    final seq = snap['seq'] as int;
    final seats = lastSeatsSeenBy(transport, anaPk);

    ScumNetworkHost adopt(Map<String, dynamic> message, {int? atSeq}) =>
        ScumNetworkHost.adopted(
        catTurnDelay: Duration.zero,
          snapshot: message,
          successorPeerId: anaPk,
          adoptedSeats: seats,
          snapshotSeq: atSeq ?? seq,
          transport: transport,
        );

    // A foreign from fails validateSnapshot (from != the host we know).
    expect(() => adopt({...snap, 'from': bertPk}), throwsArgumentError);
    // A foreign protocol version does too.
    expect(() => adopt({...snap, 'protocolVersion': 2}), throwsArgumentError);
    // A non-int seq is dropped exactly like the wire rule.
    expect(() => adopt({...snap, 'seq': 'x'}), throwsArgumentError);
    // Only the exact validated seq may rebuild the room: a lower copy and
    // a copy claimed with a higher seq are both non-increasing lies.
    expect(() => adopt({...snap, 'seq': seq - 1}), throwsArgumentError);
    expect(() => adopt(snap, atSeq: seq + 1), throwsArgumentError);
    // The successor must actually hold one of the adopted seats.
    final seatsWithoutAna = [for (final s in seats) if (s.peerId != anaPk) s];
    expect(
      () => ScumNetworkHost.adopted(
        catTurnDelay: Duration.zero,
        snapshot: snap,
        successorPeerId: anaPk,
        adoptedSeats: seatsWithoutAna,
        snapshotSeq: seq,
        transport: transport,
      ),
      throwsArgumentError,
    );
    // And the clean snapshot is accepted.
    final adopted = adopt(snap);
    addTearDown(adopted.close);
    expect(adopted.hostSeat, 1);
  });

  test('the adopted host keeps the f261 seq rule: strictly increasing, '
      'resuming at the adopted seq', () async {
    final transport = InMemoryScumTransport();
    final host = startHost(
      transport,
      [
        HumanPlayer(hostPk, 'Host'),
        HumanPlayer(bertPk, 'Bert'),
        HumanPlayer(anaPk, 'Ana'),
      ],
    );
    await drive(
      host,
      guestSeat: 2,
      until: () => snapshotsTo(transport, anaPk).length >= 3,
    );
    final snap = snapshotsTo(transport, anaPk).last;
    final seq = snap['seq'] as int;
    final seats = lastSeatsSeenBy(transport, anaPk);

    final adopted = ScumNetworkHost.adopted(
        catTurnDelay: Duration.zero,
      snapshot: snap,
      successorPeerId: anaPk,
      adoptedSeats: seats,
      snapshotSeq: seq,
      transport: transport,
      random: Random(9),
    );
    addTearDown(adopted.close);

    // The departed host becomes a cat; Bert stays the one reachable human
    // guest, so the adopted host re-elects and keeps him warm.
    await adopted.replaceDisconnectedPeerWithCat(hostPk);
    await adopted.broadcast();
    final newSnaps = snapshotsTo(transport, bertPk);
    expect(newSnaps, isNotEmpty);
    expect(newSnaps.last['seq'], greaterThan(seq));
    expect(newSnaps.last['from'], anaPk);
    final seqs = [
      for (final (_, message) in transport.sent)
        if (message['type'] == 'host_snapshot') message['seq'] as int,
    ];
    for (var i = 1; i < seqs.length; i++) {
      expect(seqs[i], greaterThan(seqs[i - 1]));
    }
  });

  test('the adopted host sends no snapshots when no reachable human guest '
      'exists', () async {
    final transport = InMemoryScumTransport();
    final host = startHost(
      transport,
      [HumanPlayer(hostPk, 'Host'), HumanPlayer(anaPk, 'Ana')],
    );
    await drive(host, guestSeat: 1);
    final snap = snapshotsTo(transport, anaPk).last;
    final seq = snap['seq'] as int;
    final seats = lastSeatsSeenBy(transport, anaPk);

    final adopted = ScumNetworkHost.adopted(
        catTurnDelay: Duration.zero,
      snapshot: snap,
      successorPeerId: anaPk,
      adoptedSeats: seats,
      snapshotSeq: seq,
      transport: transport,
      random: Random(9),
    );
    addTearDown(adopted.close);
    await adopted.replaceDisconnectedPeerWithCat(hostPk);

    // Only the successor (the host now) and cats remain: nobody to keep
    // warm, so state distribution sends no snapshot at all.
    final before = snapshotCount(transport);
    await adopted.broadcast();
    expect(snapshotCount(transport), before);
  });
}
