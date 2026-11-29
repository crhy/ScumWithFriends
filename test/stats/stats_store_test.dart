import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as Path;
import 'package:scum_with_friends/hearts/hearts_stats.dart';
import 'package:scum_with_friends/ohhell/ohhell_stats.dart';
import 'package:scum_with_friends/spades/spades_stats.dart';
import 'package:scum_with_friends/stats/stats_json.dart';
import 'package:scum_with_friends/stats/stats_store.dart';

HeartsStats heartsFixture({int numRounds = 0, int numQsTaken = 0}) {
  return HeartsStats(
    numMatches: 1,
    matchesWon: 2,
    matchesTied: 3,
    totalMatchPointsTaken: 4,
    numRounds: numRounds,
    numRoundsWithJdRule: 6,
    totalRoundPointsTakenWithoutJdRule: 7,
    totalRoundPointsTakenWithJdRule: 8,
    numQsTaken: numQsTaken,
    numJdTaken: 10,
    numMoonShoots: 11,
    numOpponentMoonShoots: 12,
  );
}

SpadesStats spadesFixture({int numMatches = 0, int totalBids = 0}) {
  return SpadesStats(
    numMatches: numMatches,
    matchesWon: 1,
    matchesTied: 2,
    totalMatchPoints: 3,
    numBagPenalties: 4,
    numRounds: 5,
    numRoundsWithBagsEnabled: 6,
    totalRoundPoints: 7,
    numBidsAttempted: 8,
    numBidsMade: 9,
    totalBids: totalBids,
    totalBagsTaken: 11,
    numNilBidsAttempted: 12,
    numNilBidsMade: 13,
    totalOpponentMatchPoints: 14,
    totalOpponentRoundPoints: 15,
    numOpponentBidsAttempted: 16,
    numOpponentBidsMade: 17,
    totalOpponentBids: 18,
    totalOpponentBagsTaken: 19,
    numOpponentNilBidsAttempted: 20,
    numOpponentNilBidsMade: 21,
  );
}

OhHellStats ohHellFixture({int numMatches = 0, int numBidsMade = 0}) {
  return OhHellStats(
    numMatches: numMatches,
    matchesWon: 1,
    matchesTied: 2,
    numRounds: 3,
    numBidsMade: numBidsMade,
  );
}

void main() {
  group('InMemoryStatsStore', () {
    test('defaults to empty() for every game before any write, never null',
        () async {
      final store = InMemoryStatsStore();

      final hearts = await store.readHeartsStats();
      expect(hearts, isNotNull);
      expect(hearts!.numMatches, 0);
      expect(hearts.matchesWon, 0);
      expect(hearts.matchesTied, 0);
      expect(hearts.totalMatchPointsTaken, 0);
      expect(hearts.numRounds, 0);
      expect(hearts.numRoundsWithJdRule, 0);
      expect(hearts.totalRoundPointsTakenWithoutJdRule, 0);
      expect(hearts.totalRoundPointsTakenWithJdRule, 0);
      expect(hearts.numQsTaken, 0);
      expect(hearts.numJdTaken, 0);
      expect(hearts.numMoonShoots, 0);
      expect(hearts.numOpponentMoonShoots, 0);

      final spades = await store.readSpadesStats();
      expect(spades, isNotNull);
      expect(spades!.numMatches, 0);
      expect(spades.matchesWon, 0);
      expect(spades.matchesTied, 0);
      expect(spades.totalMatchPoints, 0);
      expect(spades.numBagPenalties, 0);
      expect(spades.numRounds, 0);
      expect(spades.numRoundsWithBagsEnabled, 0);
      expect(spades.totalRoundPoints, 0);
      expect(spades.numBidsAttempted, 0);
      expect(spades.numBidsMade, 0);
      expect(spades.totalBids, 0);
      expect(spades.totalBagsTaken, 0);
      expect(spades.numNilBidsAttempted, 0);
      expect(spades.numNilBidsMade, 0);
      expect(spades.totalOpponentMatchPoints, 0);
      expect(spades.totalOpponentRoundPoints, 0);
      expect(spades.numOpponentBidsAttempted, 0);
      expect(spades.numOpponentBidsMade, 0);
      expect(spades.totalOpponentBids, 0);
      expect(spades.totalOpponentBagsTaken, 0);
      expect(spades.numOpponentNilBidsAttempted, 0);
      expect(spades.numOpponentNilBidsMade, 0);

      final ohHell = await store.readOhHellStats();
      expect(ohHell, isNotNull);
      expect(ohHell!.numMatches, 0);
      expect(ohHell.matchesWon, 0);
      expect(ohHell.matchesTied, 0);
      expect(ohHell.numRounds, 0);
      expect(ohHell.numBidsMade, 0);
    });

    test('write then read returns the written object (hearts)', () async {
      final store = InMemoryStatsStore();
      final stats = heartsFixture(numRounds: 42, numQsTaken: 7);
      await store.writeHeartsStats(stats);
      final round = await store.readHeartsStats();
      expect(round, isNotNull);
      expect(round!.numRounds, 42);
      expect(round.numQsTaken, 7);
      expect(round.numMatches, 1);
      expect(round.numOpponentMoonShoots, 12);
    });

    test('write then read returns the written object (spades)', () async {
      final store = InMemoryStatsStore();
      final stats = spadesFixture(numMatches: 3, totalBids: 100);
      await store.writeSpadesStats(stats);
      final round = await store.readSpadesStats();
      expect(round, isNotNull);
      expect(round!.numMatches, 3);
      expect(round.totalBids, 100);
      expect(round.numOpponentNilBidsMade, 21);
    });

    test('write then read returns the written object (oh hell)', () async {
      final store = InMemoryStatsStore();
      final stats = ohHellFixture(numMatches: 9, numBidsMade: 11);
      await store.writeOhHellStats(stats);
      final round = await store.readOhHellStats();
      expect(round, isNotNull);
      expect(round!.numMatches, 9);
      expect(round.numBidsMade, 11);
      expect(round.numRounds, 3);
    });

    test('last of two writes wins (hearts)', () async {
      final store = InMemoryStatsStore();
      await store.writeHeartsStats(heartsFixture(numRounds: 1, numQsTaken: 2));
      await store.writeHeartsStats(heartsFixture(numRounds: 99, numQsTaken: 0));
      final round = await store.readHeartsStats();
      expect(round!.numRounds, 99);
      expect(round.numQsTaken, 0);
    });

    test('last of two writes wins (spades)', () async {
      final store = InMemoryStatsStore();
      await store.writeSpadesStats(spadesFixture(numMatches: 1, totalBids: 2));
      await store.writeSpadesStats(spadesFixture(numMatches: 99, totalBids: 0));
      final round = await store.readSpadesStats();
      expect(round!.numMatches, 99);
      expect(round.totalBids, 0);
    });

    test('last of two writes wins (oh hell)', () async {
      final store = InMemoryStatsStore();
      await store.writeOhHellStats(ohHellFixture(numMatches: 1, numBidsMade: 2));
      await store.writeOhHellStats(ohHellFixture(numMatches: 99, numBidsMade: 0));
      final round = await store.readOhHellStats();
      expect(round!.numMatches, 99);
      expect(round.numBidsMade, 0);
    });
  });

  group('JsonFileStatsStore paths', () {
    late Directory temp;
    setUp(() async {
      temp = await Directory.systemTemp.createTemp('swf_stats_store_paths');
    });
    tearDown(() async {
      if (temp.existsSync()) {
        await temp.delete(recursive: true);
      }
    });

    test('the three JSON files land at <base>/hearts.json, spades.json, '
        'ohhell.json under the base directory (last path segment)', () async {
      final store = JsonFileStatsStore(baseDirectory: temp);
      await store.writeHeartsStats(heartsFixture(numRounds: 1));
      await store.writeSpadesStats(spadesFixture(numMatches: 1));
      await store.writeOhHellStats(ohHellFixture(numMatches: 1));

      final entries = temp
          .listSync()
          .whereType<File>()
          .map((f) => Path.basename(f.path))
          .toSet();
      expect(entries, containsAll(<String>[
        'hearts.json',
        'spades.json',
        'ohhell.json',
      ]));
    });
  });
}
