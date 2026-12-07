// Smoke tests for the Oh Hell AI (lib/ohhell/ohhell_ai.dart). These pin only
// that the AI's bids are legal and that it follows suit when it can. Its
// search depth and card strength are deliberately not guarded here.
import "dart:math";

import "package:flutter_test/flutter_test.dart";
import "package:scum_with_friends/cards/card.dart";
import "package:scum_with_friends/ohhell/ohhell.dart";
import "package:scum_with_friends/ohhell/ohhell_ai.dart";

const c = PlayingCard.cardsFromString;

BidRequest bidRequestFor(List<PlayingCard> hand, OhHellRuleSet rules) =>
    bidRequestWith(hand, rules, []);

BidRequest bidRequestWith(
        List<PlayingCard> hand, OhHellRuleSet rules, List<int> otherBids) =>
    BidRequest(
  rules: rules,
  scoresBeforeRound: List.filled(rules.numPlayers, 0),
  otherBids: otherBids,
  trumpCard: PlayingCard(Rank.two, Suit.clubs),
  dealerHasTrumpCard: false,
  hand: hand,
);

OhHellRound roundMidPlay(int seed, {OhHellRuleSet? rules}) {
  final round = OhHellRound.deal(
    rules: rules ?? OhHellRuleSet(),
    scores: [0, 0, 0, 0],
    dealer: 0,
    numCardsPerPlayer: 3,
    rng: Random(seed),
  );
  for (int i = 0; i < round.rules.numPlayers; i++) {
    round.setBidForPlayer(bid: 1, playerIndex: i);
  }
  round.playCard(round.legalPlaysForCurrentPlayer()[0]);
  return round;
}

void main() {
  test("Fixed bid is a quarter of the hand", () {
    final rules = OhHellRuleSet();
    final expected = {1: 0, 2: 1, 3: 1, 4: 1, 5: 1, 6: 2, 7: 2, 13: 3};
    for (final entry in expected.entries) {
      final hand = c("2C 3C 4C 5C 6C 7C 8C 9C TC JC QC KC AC").sublist(0, entry.key);
      expect(chooseBidFixed(bidRequestFor(hand, rules)), entry.value,
          reason: "hand of ${entry.key} cards");
    }
  });

  test("Monte-Carlo bids stay legal", () {
    for (final seed in [1, 2, 3]) {
      for (final handSize in [1, 2, 3]) {
        final rules = OhHellRuleSet();
        final hand = c("AS KS QS JS TS 9S 8S 7S 6S 5S 4S 3S 2S").sublist(0, handSize);
        final bid = chooseBid(bidRequestFor(hand, rules), Random(seed * 100 + handSize));
        expect(bid, greaterThanOrEqualTo(0), reason: "seed $seed, $handSize cards");
        expect(bid, lessThanOrEqualTo(handSize), reason: "seed $seed, $handSize cards");
      }
    }
  });

  test("Adjusts away from a bid that would tie the total", () {
    // Holding the top three trumps (trump 2C makes clubs trumps) the AI wins
    // all three tricks in every rollout, so its estimate is exactly 3 for
    // every seed. When bidding 3 would make the total of all bids equal the
    // three tricks, chooseBid shifts it down to 2; when it would not, the
    // estimate is kept.
    final rules = OhHellRuleSet(bidTotalCantEqualTricks: true);
    final hand = c("AC KC QC");
    for (final seed in [1, 2, 3, 4]) {
      final bid = chooseBid(bidRequestWith(hand, rules, [0, 0, 0]), Random(seed));
      expect(bid, 2, reason: "seed $seed");
      expect(0 + 0 + 0 + bid == 3, false, reason: "seed $seed bid $bid ties the trick total");
    }
    for (final seed in [1, 2, 3, 4]) {
      final bid = chooseBid(bidRequestWith(hand, rules, [1, 0, 0]), Random(seed));
      expect(bid, 3, reason: "seed $seed");
      expect(1 + 0 + 0 + bid == 3, false, reason: "seed $seed bid $bid ties the trick total");
    }
  });

  test("Card choices follow suit and are legal", () {
    for (final seed in [1, 2, 3, 4, 5]) {
      final round = roundMidPlay(seed);
      final req = CardToPlayRequest.fromRound(round);
      final legal = req.legalPlays();
      expect(legal, isNotEmpty);
      final leadSuit = req.currentTrick.cards[0].suit;
      final canFollow = req.hand.any((card) => card.suit == leadSuit);
      for (final rngSeed in [1, 2]) {
        final chosen = chooseCardRandom(req, Random(rngSeed));
        expect(legal.any((card) => card == chosen), true, reason: "seed $seed: $chosen not legal");
        expect(req.hand.any((card) => card == chosen), true, reason: "seed $seed: $chosen not in hand");
        if (canFollow) {
          expect(chosen.suit, leadSuit, reason: "seed $seed must follow $leadSuit");
        }
      }
      for (final candidate in cardsToConsiderPlaying(req, Random(7))) {
        expect(legal.any((card) => card == candidate), true);
      }
    }
  });
}
