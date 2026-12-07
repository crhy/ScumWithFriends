import "dart:convert";
import "dart:math";

import "package:flutter_test/flutter_test.dart";
import "package:scum_with_friends/cards/card.dart";
import "package:scum_with_friends/cards/trick.dart";
import "package:scum_with_friends/ohhell/ohhell.dart";
import "package:scum_with_friends/ohhell/ohhell_stats.dart";

const c = PlayingCard.cardsFromString;

void main() {
  test("Rule set defaults", () {
    final rules = OhHellRuleSet();
    expect(rules.numPlayers, 4);
    expect(rules.roundSequenceVariation, OhHellRoundSequenceVariation.tenToOneToTen);
    expect(rules.bidTotalCantEqualTricks, false);
    expect(rules.trickScoring, TrickScoring.onePointPerTrickAlways);
    expect(rules.pointsForSuccessfulBid, 10);
    expect(rules.trumpMethod, TrumpMethod.firstCardAfterDeal);
  });

  test("Round sequence variations", () {
    final tenToOne = OhHellRuleSet(roundSequenceVariation: OhHellRoundSequenceVariation.tenToOneToTen);
    expect(tenToOne.tricksPerRoundSequenceStart, 10);
    expect(tenToOne.tricksPerRoundSequenceEnd, 1);
    expect(tenToOne.numRoundsInMatch, 19);
    expect(tenToOne.pointLimit, isNull);

    final oneToThirteen = OhHellRuleSet(roundSequenceVariation: OhHellRoundSequenceVariation.oneToThirteen);
    expect(oneToThirteen.tricksPerRoundSequenceStart, 1);
    expect(oneToThirteen.tricksPerRoundSequenceEnd, 13);
    expect(oneToThirteen.numRoundsInMatch, 13);
    expect(oneToThirteen.pointLimit, isNull);

    final alwaysThirteen = OhHellRuleSet(roundSequenceVariation: OhHellRoundSequenceVariation.alwaysThirteen);
    expect(alwaysThirteen.tricksPerRoundSequenceStart, 13);
    expect(alwaysThirteen.tricksPerRoundSequenceEnd, 13);
    expect(alwaysThirteen.numRoundsInMatch, isNull);
    expect(alwaysThirteen.pointLimit, 100);
  });

  test("Points for tricks: one point per trick always", () {
    // winners: p0 twice, p1 once, p2 and p3 never.
    final tricks = [
      Trick(0, c("2C 3C 4C JC"), 0),
      Trick(1, c("5C 6C 7C QC"), 0),
      Trick(2, c("8C 9C TC KC"), 1),
    ];
    // p0 won 2, bid 2 (made); p1 won 1, bid 0 (missed, too many);
    // p2 won 0, bid 0 (made); p3 won 0, bid 1 (missed, too few).
    final bids = [2, 0, 0, 1];
    for (final successfulBidPoints in [10, 25]) {
      final rules = OhHellRuleSet(
        numPlayers: 4,
        trickScoring: TrickScoring.onePointPerTrickAlways,
        pointsForSuccessfulBid: successfulBidPoints,
      );
      // The previousPoints argument is ignored; the match folds it in later.
      final results = pointsForTricks(tricks, bids, [999, 999, 999, 999], rules);
      expect(results.map((r) => r.trickPoints), [2, 1, 0, 0]);
      expect(results.map((r) => r.madeBidPoints), [successfulBidPoints, 0, successfulBidPoints, 0]);
      expect(results.map((r) => r.totalRoundPoints),
          [2 + successfulBidPoints, 1, successfulBidPoints, 0]);
    }
  });

  test("Points for tricks: one point per trick for successful bid only", () {
    final tricks = [
      Trick(0, c("2C 3C 4C JC"), 0),
      Trick(1, c("5C 6C 7C QC"), 0),
      Trick(2, c("8C 9C TC KC"), 1),
    ];
    final bids = [2, 0, 0, 1];
    for (final successfulBidPoints in [10, 25]) {
      final rules = OhHellRuleSet(
        numPlayers: 4,
        trickScoring: TrickScoring.onePointPerTrickSuccessfulBidOnly,
        pointsForSuccessfulBid: successfulBidPoints,
      );
      final results = pointsForTricks(tricks, bids, [0, 0, 0, 0], rules);
      // Only players who made their bid score for the tricks they took.
      expect(results.map((r) => r.trickPoints), [2, 0, 0, 0]);
      expect(results.map((r) => r.madeBidPoints), [successfulBidPoints, 0, successfulBidPoints, 0]);
      expect(results.map((r) => r.totalRoundPoints),
          [2 + successfulBidPoints, 0, successfulBidPoints, 0]);
    }
  });

  test("Points for tricks: no points per trick", () {
    final tricks = [
      Trick(0, c("2C 3C 4C JC"), 0),
      Trick(1, c("5C 6C 7C QC"), 0),
      Trick(2, c("8C 9C TC KC"), 1),
    ];
    final bids = [2, 0, 0, 1];
    for (final successfulBidPoints in [10, 25]) {
      final rules = OhHellRuleSet(
        numPlayers: 4,
        trickScoring: TrickScoring.noPointsPerTrick,
        pointsForSuccessfulBid: successfulBidPoints,
      );
      final results = pointsForTricks(tricks, bids, [0, 0, 0, 0], rules);
      expect(results.map((r) => r.trickPoints), [0, 0, 0, 0]);
      expect(results.map((r) => r.madeBidPoints), [successfulBidPoints, 0, successfulBidPoints, 0]);
      expect(results.map((r) => r.totalRoundPoints),
          [successfulBidPoints, 0, successfulBidPoints, 0]);
    }
  });

  test("Dealer has trump card by method", () {
    for (final method in TrumpMethod.values) {
      final rules = OhHellRuleSet(trumpMethod: method);
      final round = OhHellRound.deal(
        rules: rules,
        scores: [0, 0, 0, 0],
        dealer: 1,
        numCardsPerPlayer: 3,
        rng: Random(7),
      );
      expect(round.dealerHasTrumpCard(), method == TrumpMethod.dealerLastCard);
      expect(round.trumpSuit, round.trumpCard.suit);
    }
    // With a full 13-card deal there is no card after the deal, so the
    // firstCardAfterDeal method falls back to the dealer's first card.
    final fullDeal = OhHellRound.deal(
      rules: OhHellRuleSet(trumpMethod: TrumpMethod.firstCardAfterDeal),
      scores: [0, 0, 0, 0],
      dealer: 2,
      numCardsPerPlayer: 13,
      rng: Random(9),
    );
    expect(fullDeal.dealerHasTrumpCard(), true);
  });

  test("Bid total can't equal tricks", () {
    for (final flag in [true, false]) {
      final rules = OhHellRuleSet(bidTotalCantEqualTricks: flag);
      final round = OhHellRound.deal(
        rules: rules,
        scores: [0, 0, 0, 0],
        dealer: 0,
        numCardsPerPlayer: 3,
        rng: Random(11),
      );
      // Two players still unbidding: nothing is disallowed yet.
      round.setBidForPlayer(bid: 1, playerIndex: 1);
      expect(round.disallowedBidForCurrentBidder(), isNull);

      round.setBidForPlayer(bid: 1, playerIndex: 2);
      round.setBidForPlayer(bid: 0, playerIndex: 3);
      // Player 0 is the only unbidding player; 2 of 3 tricks are bid, so a bid
      // of 1 would make the total equal the number of tricks.
      expect(round.disallowedBidForCurrentBidder(), flag ? 1 : isNull);

      // The engine reports the disallowed bid; the UI (ohhell_ui.dart) blocks
      // it and the AI adjusts, but setBidForPlayer itself still takes it.
      round.setBidForPlayer(bid: 1, playerIndex: 0);
      expect(round.status, OhHellRoundStatus.playing);
      expect(round.bidsInOrderMade(), [1, 1, 0, 1]);
      // Everyone has bid, so there is no current bidder.
      expect(round.disallowedBidForCurrentBidder(), isNull);
    }
  });

  test("Round JSON round trip", () {
    final round = OhHellRound.deal(
      rules: OhHellRuleSet(),
      scores: [5, 6, 7, 8],
      dealer: 2,
      numCardsPerPlayer: 3,
      rng: Random(3),
    );
    round.setBidForPlayer(bid: 1, playerIndex: 0);
    round.setBidForPlayer(bid: 0, playerIndex: 1);
    round.setBidForPlayer(bid: 2, playerIndex: 2);
    round.setBidForPlayer(bid: 0, playerIndex: 3);
    // Two cards into the first trick.
    for (int i = 0; i < 2; i++) {
      final legal = round.legalPlaysForCurrentPlayer();
      round.playCard(legal[0]);
    }
    expect(round.status, OhHellRoundStatus.playing);

    final json = round.toJson();
    expect(json["status"], "playing");
    expect(json["dealer"], 2);
    expect(json["numCardsPerPlayer"], 3);
    expect(json["initialScores"], [5, 6, 7, 8]);
    expect((json["players"] as List).length, 4);
    expect((json["currentTrick"] as Map<String, dynamic>)["cards"], isA<String>());

    final restored = OhHellRound.fromJson(jsonDecode(jsonEncode(json)) as Map<String, dynamic>);
    expect(jsonEncode(restored.toJson()), jsonEncode(json));
    expect(restored.status, round.status);
    expect(restored.dealer, round.dealer);
    expect(restored.numCardsPerPlayer, round.numCardsPerPlayer);
    expect(restored.trumpCard, round.trumpCard);
    expect(restored.initialScores, round.initialScores);
    expect(restored.currentTrick.cards.length, 2);
    for (int i = 0; i < 4; i++) {
      expect(restored.players[i].hand, round.players[i].hand);
      expect(restored.players[i].bid, round.players[i].bid);
    }

    // A tampered bid survives the restore and is what scoring will use.
    final tampered = jsonDecode(jsonEncode(json)) as Map<String, dynamic>;
    (tampered["players"] as List)[1]["bid"] = 2;
    final tamperedRound = OhHellRound.fromJson(tampered);
    expect(tamperedRound.players[1].bid, 2);
    expect(restored.players[1].bid, 0);
  });

  test("Match scores are initial scores plus round points", () {
    final rules = OhHellRuleSet(
      roundSequenceVariation: OhHellRoundSequenceVariation.oneToThirteen,
      trickScoring: TrickScoring.onePointPerTrickAlways,
      pointsForSuccessfulBid: 10,
    );
    final match = OhHellMatch(rules, Random(5));
    expect(match.currentRound.numCardsPerPlayer, 1);
    match.currentRound.initialScores = [100, 200, 300, 400];
    final round = match.currentRound;
    expect(match.scores, [100, 200, 300, 400]);

    for (int i = 0; i < rules.numPlayers; i++) {
      round.setBidForPlayer(bid: 1, playerIndex: i);
    }
    while (!round.isOver()) {
      round.playCard(round.legalPlaysForCurrentPlayer()[0]);
    }
    final taken = round.pointsTaken();
    expect(match.scores, List.generate(4, (i) => round.initialScores[i] + taken[i].totalRoundPoints));
    // Exactly one seat took the only trick and made its bid of 1: 1 trick
    // point plus the 10-point successful-bid bonus; everyone else scored 0.
    final gains = List.generate(4, (i) => match.scores[i] - round.initialScores[i]);
    expect(gains.where((g) => g == 11).length, 1);
    expect(gains.where((g) => g == 0).length, 3);
    expect(gains.reduce(max), 11);
  });

  test("Oh Hell stats JSON round trip", () {
    final empty = OhHellStats.empty();
    expect(empty.numMatches, 0);
    expect(empty.matchesWon, 0);
    expect(empty.matchesTied, 0);
    expect(empty.numRounds, 0);
    expect(empty.numBidsMade, 0);
    expect(OhHellStats.fromJson(empty.toJson()).toJson(), empty.toJson());

    final stats = OhHellStats(
      numMatches: 7,
      matchesWon: 4,
      matchesTied: 1,
      numRounds: 33,
      numBidsMade: 21,
    );
    final json = stats.toJson();
    expect(json["__version__"], 1);
    expect(json["numMatches"], 7);
    expect(json["matchesWon"], 4);
    expect(json["matchesTied"], 1);
    expect(json["numRounds"], 33);
    expect(json["numBidsMade"], 21);
    final restored = OhHellStats.fromJson(jsonDecode(jsonEncode(json)) as Map<String, dynamic>);
    expect(restored.numMatches, 7);
    expect(restored.matchesWon, 4);
    expect(restored.matchesTied, 1);
    expect(restored.numRounds, 33);
    expect(restored.numBidsMade, 21);
    expect(restored.toJson(), json);
  });
}
