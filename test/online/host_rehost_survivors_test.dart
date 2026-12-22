import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:scum_with_friends/online/host_snapshot.dart';
import 'package:scum_with_friends/online/scum_network.dart';
import 'package:scum_with_friends/online/scum_transport.dart';

/// The host_snapshot_test.dart / host_takeover_test.dart harness: a peerId IS
/// the install's 64-char hex pubkey, so pad one letter into a full pubkey and
/// the hex order is trivial to see (ana < bert < host < zoe).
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

/// Plays the room's host seat and an optional guest seat through the match
/// the way the host UI would, broadcasting - and snapshotting - on every
/// applied command; cats advance on their own. Every command goes through
/// [send], which is how a caller can make one seat's commands arrive over its
/// game channel instead of straight into the engine.
Future<void> drive(
  ScumNetworkHost host, {
  required Future<void> Function(int seat, Map<String, dynamic> command) send,
  int guestSeat = -1,
  bool Function()? until,
}) async {
  final own = host.hostSeat;
  for (var guard = 0; guard < 10000; guard++) {
    if (until != null && until()) return;
    final view = host.viewForSeat(own);
    if (view.matchOver) return;
    if (view.roundOver) {
      await send(own, {'command': 'next_round'});
      continue;
    }
    if (view.roundStatus == 'trading') {
      var acted = false;
      for (final seat in [own, if (guestSeat > 0) guestSeat]) {
        final seatView = host.viewForSeat(seat);
        if (seatView.tradeCardsRequired > 0) {
          await send(seat, {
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
      await send(current, {
        'command': 'play',
        'cards': seatView.legalPlays.first,
      });
    } else if (seatView.canPass) {
      await send(current, {'command': 'pass'});
    } else {
      return;
    }
  }
}

/// The seats exactly as [peerId] last SAW them on the game channel - the seat
/// list an adopted takeover rebuilds the room from.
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

/// Replaces the quiet in-process receivers with capturing ones, so a test can
/// read what each seat's game channel was actually sent.
Map<String, List<Map<String, dynamic>>> watch(
  InMemoryScumTransport transport,
  List<String> peerIds,
) {
  final received = <String, List<Map<String, dynamic>>>{};
  for (final peerId in peerIds) {
    received[peerId] = [];
    transport.registerPeer(peerId, (message) => received[peerId]!.add(message));
  }
  return received;
}

List<Map<String, dynamic>> sentTo(
  Map<String, List<Map<String, dynamic>>> received,
  String peerId,
  String type,
) => [
  for (final message in received[peerId] ?? const <Map<String, dynamic>>[])
    if (message['type'] == type) message,
];

void main() {
  test('the re-host signal: wire shape, survivor gate, and which seats it names',
      () async {
    final transport = InMemoryScumTransport();
    final host = startHost(
      transport,
      [HumanPlayer(hostPk, 'Host'), HumanPlayer(anaPk, 'Ana')],
    );

    final signal = buildRehostSignal(anaPk, 5, [bertPk]);
    expect(signal['type'], 'rehost_survivors');
    // The f264/f261 protocol is unchanged: no version bump for a re-host.
    expect(signal['protocolVersion'], ScumNetworkHost.protocolVersion);
    expect(signal['seq'], 5);
    expect(signal['from'], anaPk);
    expect(signal['survivors'], [bertPk]);

    expect(validateRehostSignal(signal, anaPk, bertPk, null), isTrue);
    // The f252 replay rule verbatim, anchored per signal: a survivor never
    // holds a snapshot, only the elected successor does.
    expect(validateRehostSignal(signal, anaPk, bertPk, 5), isFalse);
    expect(validateRehostSignal({...signal, 'seq': 4}, anaPk, bertPk, 5), isFalse);
    expect(validateRehostSignal({...signal, 'seq': 6}, anaPk, bertPk, 5), isTrue);
    expect(validateRehostSignal({...signal, 'seq': '5'}, anaPk, bertPk, null), isFalse);
    // Only the adopted host's own name counts, and only as a rehost_survivors.
    expect(validateRehostSignal(signal, bertPk, bertPk, null), isFalse);
    expect(
      validateRehostSignal({...signal, 'from': hostPk}, anaPk, bertPk, null),
      isFalse,
    );
    expect(
      validateRehostSignal({...signal, 'type': 'game_state'}, anaPk, bertPk, null),
      isFalse,
    );
    expect(
      validateRehostSignal(
        {...signal, 'protocolVersion': 2},
        anaPk,
        bertPk,
        null,
      ),
      isFalse,
    );
    // A signal that does not name this install is not for it.
    expect(
      validateRehostSignal({...signal, 'survivors': [zoePk]}, anaPk, bertPk, null),
      isFalse,
    );

    // The seats the signal names are exactly the surviving humans: never the
    // adopted host's own seat, never a cat.
    expect(survivorPeers(hostPk, host.seats), [anaPk]);
    expect(survivorPeers(anaPk, host.seats), [hostPk]);
  });

  test('survivors re-host to the adopted host and the match finishes on its '
      'device, seat for seat', () async {
    final transport = InMemoryScumTransport();
    final host = startHost(
      transport,
      [
        HumanPlayer(hostPk, 'Host'),
        HumanPlayer(bertPk, 'Bert'),
        HumanPlayer(anaPk, 'Ana'),
      ],
    );
    // Drive into real mid-match state; ana, the lowest hex human, holds the
    // snapshots.
    await drive(
      host,
      send: host.submitCommand,
      guestSeat: 2,
      until: () => snapshotsTo(transport, anaPk).length >= 3,
    );
    final snap = snapshotsTo(transport, anaPk).last;
    final seq = snap['seq'] as int;
    final seats = lastSeatsSeenBy(transport, anaPk);

    // The host is exactly the elected successor: the same deterministic
    // lowest-hex election f261/f264 use.
    expect(electedSuccessor(hostPk, [bertPk, anaPk]), anaPk);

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
    final received = watch(transport, [bertPk, anaPk]);

    // The departed host's seat goes to a cat, then every surviving seat is
    // pointed at the adopted host - exactly as the lobby does it.
    await adopted.replaceDisconnectedPeerWithCat(hostPk);
    await adopted.rehostSurvivors();

    final signals = sentTo(received, bertPk, 'rehost_survivors');
    expect(signals, hasLength(1));
    expect(
      signals.single,
      buildRehostSignal(anaPk, seq, [bertPk]),
    );
    expect(
      adopted.rehostPendingFor(bertPk),
      isTrue,
      reason: 'Bert has been named, but has not re-registered yet.',
    );
    // The successor plays its own seat, so it is never a survivor; the
    // departed host's seat is a cat and the empty seat always was.
    expect(sentTo(received, anaPk, 'rehost_survivors'), isEmpty);

    // Bert re-registers on the game channel the adopted host just opened.
    await adopted.acceptPeerMessage(bertPk, {
      'type': 'rehost_ack',
      'peerId': bertPk,
      'protocolVersion': ScumNetworkHost.protocolVersion,
    });
    expect(adopted.rehostPendingFor(bertPk), isFalse);
    // The seat survived the migration: still Bert's, still a human seat, and
    // its filtered view is flowing on the new channel.
    expect(adopted.seatForPeer(bertPk), 1);
    expect(adopted.seats[1].isCat, isFalse);
    expect(adopted.seats[1].peerId, bertPk);
    expect(sentTo(received, bertPk, 'game_state'), isNotEmpty);

    // Bert's commands ride that channel from now on, numbered by its seat
    // like any guest's; ana keeps playing its own seat.
    var outbound = 0;
    Future<void> play(int seat, Map<String, dynamic> command) => seat == 1
        ? adopted.acceptPeerMessage(bertPk, {
            'type': 'game_command',
            'protocolVersion': ScumNetworkHost.protocolVersion,
            'seq': ++outbound,
            ...command,
          })
        : adopted.submitCommand(seat, command);
    await drive(adopted, send: play, guestSeat: 1);

    // The match finishes on the adopted host's device with nobody seated to a
    // cat and the host still exactly the elected successor.
    final finalView = adopted.viewForSeat(2);
    expect(finalView.matchOver, isTrue);
    expect(adopted.match.roundsCompleted, adopted.match.rules.numRounds);
    expect(adopted.match.scores, hasLength(4));
    expect(finalView.scores, adopted.match.scores);
    expect(finalView.winningSeats, isNotEmpty);
    expect(adopted.hostSeat, adopted.seatForPeer(anaPk));
    expect(adopted.seats[adopted.hostSeat].peerId, anaPk);
    expect(adopted.seats[1].isCat, isFalse);
    expect(adopted.seatForPeer(bertPk), 1);
    // Bert kept its seat the whole match: every view was its own.
    final bertViews = sentTo(received, bertPk, 'game_state');
    expect(bertViews.length, greaterThan(1));
    for (final view in bertViews) {
      expect(
        OnlineScumView.fromJson(Map<String, dynamic>.from(view['view'] as Map))
            .localSeat,
        1,
      );
    }
    // The successor never hands itself a signal and never gets its own view.
    expect(sentTo(received, anaPk, 'rehost_survivors'), isEmpty);
    expect(sentTo(received, anaPk, 'game_state'), isEmpty);
  });

  test('the adopted host refuses re-registration it never asked for', () async {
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
      send: host.submitCommand,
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
    final received = watch(transport, [bertPk, anaPk]);
    await adopted.replaceDisconnectedPeerWithCat(hostPk);

    // Nothing has been re-hosted, so an ack changes nothing at all.
    expect(adopted.rehostPendingFor(bertPk), isFalse);
    final before = sentTo(received, bertPk, 'game_state').length;
    await adopted.acceptPeerMessage(bertPk, {
      'type': 'rehost_ack',
      'peerId': bertPk,
      'protocolVersion': ScumNetworkHost.protocolVersion,
    });
    expect(sentTo(received, bertPk, 'game_state').length, before);

    // A stranger is not a seat, so its ack is not either.
    await adopted.acceptPeerMessage(zoePk, {
      'type': 'rehost_ack',
      'peerId': zoePk,
      'protocolVersion': ScumNetworkHost.protocolVersion,
    });
    expect(adopted.seatForPeer(zoePk), isNull);

    // Now Bert has been named - but an ack on another protocol version is
    // ignored like every other host message, until the right one lands.
    await adopted.rehostSurvivors();
    expect(adopted.rehostPendingFor(bertPk), isTrue);
    await adopted.acceptPeerMessage(bertPk, {
      'type': 'rehost_ack',
      'peerId': bertPk,
      'protocolVersion': 2,
    });
    expect(adopted.rehostPendingFor(bertPk), isTrue);
    await adopted.acceptPeerMessage(bertPk, {
      'type': 'rehost_ack',
      'peerId': bertPk,
      'protocolVersion': ScumNetworkHost.protocolVersion,
    });
    expect(adopted.rehostPendingFor(bertPk), isFalse);
    expect(adopted.seatForPeer(bertPk), 1);
    expect(adopted.seats[1].isCat, isFalse);
  });
}
