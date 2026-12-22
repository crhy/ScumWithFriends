import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:scum_with_friends/online/scum_network.dart';

void main() {
  test('one human fills the other three seats with cats', () {
    final host = ScumNetworkHost(
        catTurnDelay: Duration.zero,
      humans: const [HumanPlayer('host-peer', 'Host')],
      sendToPeer: (peerId, message) async => true,
      random: Random(1),
    );

    final view = host.viewForSeat(0);
    expect(view.seats, hasLength(4));
    expect(view.seats.where((seat) => seat.isCat), hasLength(3));
    expect(view.handCounts, hasLength(4));
    expect(view.handCounts, everyElement(inInclusiveRange(0, 13)));
    expect(view.handCounts[0], 13);
    expect(
      view.hand.isEmpty ? 0 : view.hand.split(' ').length,
      view.handCounts[0],
    );
  });

  test('seat view contains only the local hand', () {
    final host = ScumNetworkHost(
        catTurnDelay: Duration.zero,
      humans: const [
        HumanPlayer('host-peer', 'Host'),
        HumanPlayer('guest-peer', 'Guest'),
      ],
      sendToPeer: (peerId, message) async => true,
      random: Random(2),
    );

    final hostView = host.viewForSeat(0);
    final guestView = host.viewForSeat(1);

    expect(hostView.localSeat, 0);
    expect(guestView.localSeat, 1);
    expect(hostView.hand, isNot(equals(guestView.hand)));
    expect(hostView.toJson().containsKey('players'), isFalse);
    expect(guestView.toJson().containsKey('players'), isFalse);
  });
}
