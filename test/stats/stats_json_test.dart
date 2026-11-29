import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:scum_with_friends/hearts/hearts_stats.dart';
import 'package:scum_with_friends/ohhell/ohhell_stats.dart';
import 'package:scum_with_friends/spades/spades_stats.dart';
import 'package:scum_with_friends/stats/stats_json.dart';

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
  late Directory temp;
  late JsonFileStatsStore store;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('swf_stats_json');
    store = JsonFileStatsStore(baseDirectory: temp);
  });
  tearDown(() async {
    if (temp.existsSync()) {
      await temp.delete(recursive: true);
    }
  });

  test('before any write, JsonFile reads return null '
      '(asymmetry with InMemory which returns empty())', () async {
    expect(await store.readHeartsStats(), isNull);
    expect(await store.readSpadesStats(), isNull);
    expect(await store.readOhHellStats(), isNull);
  });

  test('write then read round-trips every HeartsStats value', () async {
    final stats = heartsFixture(numRounds: 42, numQsTaken: 7);
    await store.writeHeartsStats(stats);
    final round = await store.readHeartsStats();
    expect(round, isNotNull);
    expect(round!.numMatches, stats.numMatches);
    expect(round.matchesWon, stats.matchesWon);
    expect(round.matchesTied, stats.matchesTied);
    expect(round.totalMatchPointsTaken, stats.totalMatchPointsTaken);
    expect(round.numRounds, stats.numRounds);
    expect(round.numRoundsWithJdRule, stats.numRoundsWithJdRule);
    expect(round.totalRoundPointsTakenWithoutJdRule,
        stats.totalRoundPointsTakenWithoutJdRule);
    expect(round.totalRoundPointsTakenWithJdRule,
        stats.totalRoundPointsTakenWithJdRule);
    expect(round.numQsTaken, stats.numQsTaken);
    expect(round.numJdTaken, stats.numJdTaken);
    expect(round.numMoonShoots, stats.numMoonShoots);
    expect(round.numOpponentMoonShoots, stats.numOpponentMoonShoots);
  });

  test('write then read round-trips every SpadesStats value', () async {
    final stats = spadesFixture(numMatches: 3, totalBids: 100);
    await store.writeSpadesStats(stats);
    final round = await store.readSpadesStats();
    expect(round, isNotNull);
    expect(round!.numMatches, stats.numMatches);
    expect(round.matchesWon, stats.matchesWon);
    expect(round.matchesTied, stats.matchesTied);
    expect(round.totalMatchPoints, stats.totalMatchPoints);
    expect(round.numBagPenalties, stats.numBagPenalties);
    expect(round.numRounds, stats.numRounds);
    expect(round.numRoundsWithBagsEnabled, stats.numRoundsWithBagsEnabled);
    expect(round.totalRoundPoints, stats.totalRoundPoints);
    expect(round.numBidsAttempted, stats.numBidsAttempted);
    expect(round.numBidsMade, stats.numBidsMade);
    expect(round.totalBids, stats.totalBids);
    expect(round.totalBagsTaken, stats.totalBagsTaken);
    expect(round.numNilBidsAttempted, stats.numNilBidsAttempted);
    expect(round.numNilBidsMade, stats.numNilBidsMade);
    expect(round.totalOpponentMatchPoints, stats.totalOpponentMatchPoints);
    expect(round.totalOpponentRoundPoints, stats.totalOpponentRoundPoints);
    expect(round.numOpponentBidsAttempted, stats.numOpponentBidsAttempted);
    expect(round.numOpponentBidsMade, stats.numOpponentBidsMade);
    expect(round.totalOpponentBids, stats.totalOpponentBids);
    expect(round.totalOpponentBagsTaken, stats.totalOpponentBagsTaken);
    expect(round.numOpponentNilBidsAttempted, stats.numOpponentNilBidsAttempted);
    expect(round.numOpponentNilBidsMade, stats.numOpponentNilBidsMade);
  });

  test('write then read round-trips every OhHellStats value', () async {
    final stats = ohHellFixture(numMatches: 9, numBidsMade: 11);
    await store.writeOhHellStats(stats);
    final round = await store.readOhHellStats();
    expect(round, isNotNull);
    expect(round!.numMatches, stats.numMatches);
    expect(round.matchesWon, stats.matchesWon);
    expect(round.matchesTied, stats.matchesTied);
    expect(round.numRounds, stats.numRounds);
    expect(round.numBidsMade, stats.numBidsMade);
  });

  test('a corrupt file (garbage bytes) makes read return null, NOT throw',
      () async {
    final file = File('${temp.path}/hearts.json');
    await file.writeAsString('this is not valid json {{{', flush: true);
    expect(await store.readHeartsStats(), isNull);

    final file2 = File('${temp.path}/spades.json');
    await file2.writeAsString('\x00\x01not json', flush: true);
    expect(await store.readSpadesStats(), isNull);

    final file3 = File('${temp.path}/ohhell.json');
    await file3.writeAsString(']', flush: true);
    expect(await store.readOhHellStats(), isNull);
  });

  test('a missing file makes read return null', () async {
    // Nothing written yet, the dir exists but each JSON file does not.
    expect(File('${temp.path}/hearts.json').existsSync(), isFalse);
    expect(await store.readHeartsStats(), isNull);

    expect(File('${temp.path}/spades.json').existsSync(), isFalse);
    expect(await store.readSpadesStats(), isNull);

    expect(File('${temp.path}/ohhell.json').existsSync(), isFalse);
    expect(await store.readOhHellStats(), isNull);
  });

  test('two stores over the same dir see each other\'s writes '
      '(real persistence, not in-memory)', () async {
    final other = JsonFileStatsStore(baseDirectory: temp);

    await store.writeHeartsStats(heartsFixture(numRounds: 33, numQsTaken: 4));
    expect(await other.readHeartsStats(), isNotNull,
        reason: 'other store must see the first store\'s hearts write');
    expect((await other.readHeartsStats())!.numRounds, 33);
    expect((await other.readHeartsStats())!.numQsTaken, 4);

    await other.writeSpadesStats(spadesFixture(numMatches: 7, totalBids: 200));
    expect(await store.readSpadesStats(), isNotNull,
        reason: 'first store must see the other store\'s spades write');
    expect((await store.readSpadesStats())!.numMatches, 7);
    expect((await store.readSpadesStats())!.totalBids, 200);

    await store.writeOhHellStats(ohHellFixture(numMatches: 5, numBidsMade: 6));
    expect(await other.readOhHellStats(), isNotNull);
    expect((await other.readOhHellStats())!.numMatches, 5);
    expect((await other.readOhHellStats())!.numBidsMade, 6);

    // The bytes on disk really are JSON, not in-memory only.
    final raw = await File('${temp.path}/hearts.json').readAsString();
    final decoded = jsonDecode(raw) as Map<String, dynamic>;
    expect(decoded['numRounds'], 33);
    expect(decoded['numQsTaken'], 4);
  });
}
