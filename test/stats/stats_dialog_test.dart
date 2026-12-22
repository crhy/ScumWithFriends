// Guards the untested StatsDialog (lib/stats_dialog.dart): the per-game stats
// tables the settings UI reads. Pins the "Statistics" title and the OK/onClose
// button, that the table only renders once _loadStats has completed, the three
// selectedMatchType branches (hearts/spades/ohHell, plus the Scum fall-through
// to SizedBox), the exact row label lists, the computed values (Rounds played
// (no J♦) = numRounds - numRoundsWithJdRule, the "<made>/<attempted>" slash
// strings), the toStringAsFixed(1)/(2) precisions, and the "--" fallbacks when
// a denominator is 0 (empty stats). The fixtures are the heartsFixture /
// spadesFixture / ohHellFixture builders from test/stats/stats_store_test.dart.
// Ends with tamper self-tests under build/stats-dialog/ scratch copies proving
// the guards are not vacuous.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:scum_with_friends/common.dart';
import 'package:scum_with_friends/common_ui.dart';
import 'package:scum_with_friends/hearts/hearts_stats.dart';
import 'package:scum_with_friends/ohhell/ohhell_stats.dart';
import 'package:scum_with_friends/spades/spades_stats.dart';
import 'package:scum_with_friends/stats/stats_store.dart';
import 'package:scum_with_friends/stats_dialog.dart';

import 'stats_store_test.dart' show heartsFixture, spadesFixture, ohHellFixture;

Layout makeLayout() => Layout()
  ..displaySize = const Size(800, 600)
  ..playerHeight = 80
  ..padding = EdgeInsets.zero;

// The full ordered name/value cell list of the hearts table for
// heartsFixture(numRounds: 10, numQsTaken: 9):
//   Average points/match = 4/1 = 4.0
//   Rounds played (no J♦) = numRounds - numRoundsWithJdRule = 10 - 6 = 4
//   Avg points/round (no J♦) = 7/4 = 1.75 (toStringAsFixed(2))
//   Rounds played (with J♦) = 6
//   Avg points/round (with J♦) = 8/6 = 1.33 (toStringAsFixed(2))
const expectedHeartsCells = [
  "Matches played", "1",
  "Matches won", "2",
  "Matches tied", "3",
  "Average points/match", "4.0",
  "Rounds played (no J♦)", "4",
  "Avg points/round (no J♦)", "1.75",
  "Rounds played (with J♦)", "6",
  "Avg points/round (with J♦)", "1.33",
  "Q♠ taken", "9",
  "J♦ taken", "10",
  "Moon shoots", "11",
  "Opponent moon shoots", "12",
];

// spadesFixture(numMatches: 3, totalBids: 100):
//   Average points/match = 3/3 = 1.0 (toStringAsFixed(1))
//   Opp. average points/match = 14/3 = 4.7 (toStringAsFixed(1))
//   Bids made/attempted = 9/8, Average bid = 100/8 = 12.50 (toStringAsFixed(2))
//   Nil made/attempted = 13/12, Average bags = 11/6 = 1.83 (toStringAsFixed(2))
//   Opp. bids made/attempted = 17/16, Opp. average bid = 18/16 = 1.13
//   Opp. nil made/attempted = 21/20, Opp. average bags = 19/6 = 3.17
const expectedSpadesCells = [
  "Matches played", "3",
  "Matches won", "1",
  "Average points/match", "1.0",
  "Opp. average points/match", "4.7",
  "Bids made/attempted", "9/8",
  "Average bid", "12.50",
  "Nil made/attempted", "13/12",
  "Average bags", "1.83",
  "Opp. bids made/attempted", "17/16",
  "Opp. average bid", "1.13",
  "Opp. nil made/attempted", "21/20",
  "Opp. average bags", "3.17",
];

// ohHellFixture(numMatches: 9, numBidsMade: 11): Bids made/attempted is
// numBidsMade/numRounds = 11/3.
const expectedOhHellCells = [
  "Matches played", "9",
  "Matches won", "1",
  "Matches tied", "2",
  "Bids made/attempted", "11/3",
];

/// A store whose reads hang until each Completer fires; used to pin that the
/// table only appears after _loadStats' three awaits have completed.
class DeferredStatsStore implements StatsStore {
  final Completer<HeartsStats?> hearts = Completer<HeartsStats?>();
  final Completer<SpadesStats?> spades = Completer<SpadesStats?>();
  final Completer<OhHellStats?> ohHell = Completer<OhHellStats?>();

  @override
  Future<HeartsStats?> readHeartsStats() => hearts.future;
  @override
  Future<void> writeHeartsStats(HeartsStats stats) async {}
  @override
  Future<SpadesStats?> readSpadesStats() => spades.future;
  @override
  Future<void> writeSpadesStats(SpadesStats stats) async {}
  @override
  Future<OhHellStats?> readOhHellStats() => ohHell.future;
  @override
  Future<void> writeOhHellStats(OhHellStats stats) async {}
}

Future<void> pumpStats(WidgetTester tester, StatsStore store,
    {void Function()? onClose}) async {
  await tester.pumpWidget(MaterialApp(
    home: StatsDialog(
      layout: makeLayout(),
      statsStore: store,
      onClose: onClose ?? () {},
    ),
  ));
  await tester.pumpAndSettle();
}

/// The dialog's table cells in document order: name, value, name, value, ...
List<String> tableCells(WidgetTester tester) => tester
    .widgetList<Text>(find.descendant(of: find.byType(Table), matching: find.byType(Text)))
    .map((t) => t.data ?? t.textSpan!.toPlainText())
    .toList();

void selectMatch(WidgetTester tester, GameType type) {
  tester.widget<GameTypeDropdown>(find.byType(GameTypeDropdown)).onChanged(type);
}

void main() {
  final seeded = () {
    final store = InMemoryStatsStore();
    store.writeHeartsStats(heartsFixture(numRounds: 10, numQsTaken: 9));
    store.writeSpadesStats(spadesFixture(numMatches: 3, totalBids: 100));
    store.writeOhHellStats(ohHellFixture(numMatches: 9, numBidsMade: 11));
    return store;
  };

  group("StatsDialog chrome", () {
    testWidgets("shows the Statistics title and an OK button bound to onClose",
        (tester) async {
      var closed = 0;
      await pumpStats(tester, seeded(), onClose: () => closed++);

      expect(find.text("Statistics"), findsOneWidget);
      expect(find.text("OK"), findsOneWidget);
      expect(closed, 0);

      await tester.tap(find.text("OK"));
      await tester.pumpAndSettle();
      expect(closed, 1);
    });

    testWidgets("the table renders only after _loadStats completes, not before",
        (tester) async {
      final store = DeferredStatsStore();
      await tester.pumpWidget(MaterialApp(
        home: StatsDialog(layout: makeLayout(), statsStore: store, onClose: () {}),
      ));
      await tester.pump();

      // loaded == false: the dialog is up but no table rows yet.
      expect(find.text("Statistics"), findsOneWidget);
      expect(find.text("OK"), findsOneWidget);
      expect(find.byType(Table), findsNothing);
      expect(find.text("Matches played"), findsNothing);

      store.hearts.complete(heartsFixture(numRounds: 10, numQsTaken: 9));
      store.spades.complete(spadesFixture(numMatches: 3, totalBids: 100));
      store.ohHell.complete(ohHellFixture(numMatches: 9, numBidsMade: 11));
      await tester.pumpAndSettle();

      expect(find.byType(Table), findsOneWidget);
      expect(tableCells(tester), equals(expectedHeartsCells));
    });
  });

  group("selectedMatchType table branches", () {
    testWidgets("defaults to the hearts table", (tester) async {
      await pumpStats(tester, seeded());
      expect(tester.widget<GameTypeDropdown>(find.byType(GameTypeDropdown)).gameType,
          GameType.hearts);
      expect(tableCells(tester), equals(expectedHeartsCells));
    });

    testWidgets("switching to Spades swaps in the spades table", (tester) async {
      await pumpStats(tester, seeded());
      selectMatch(tester, GameType.spades);
      await tester.pumpAndSettle();
      expect(tableCells(tester), equals(expectedSpadesCells));
    });

    testWidgets("switching to Oh Hell swaps in the ohHell table", (tester) async {
      await pumpStats(tester, seeded());
      selectMatch(tester, GameType.ohHell);
      await tester.pumpAndSettle();
      expect(tableCells(tester), equals(expectedOhHellCells));
    });

    testWidgets("any other GameType (Scum) falls through to SizedBox: no table",
        (tester) async {
      await pumpStats(tester, seeded());
      selectMatch(tester, GameType.scum);
      await tester.pumpAndSettle();
      expect(find.byType(Table), findsNothing);
      expect(find.text("Statistics"), findsOneWidget);
      expect(find.text("OK"), findsOneWidget);
    });
  });

  group("computed rows and precisions", () {
    testWidgets("hearts: Rounds played (no J♦) = numRounds - numRoundsWithJdRule "
        "and the 1/2-decimal precisions", (tester) async {
      // Fixture: numRounds 10, numRoundsWithJdRule 6 -> 4; 7/4=1.75; 8/6=1.33.
      await pumpStats(tester, seeded());
      expect(tableCells(tester), equals(expectedHeartsCells));
      final cells = tableCells(tester);
      expect(cells[cells.indexOf("Rounds played (no J♦)") + 1], "4");
      expect(cells[cells.indexOf("Avg points/round (no J♦)") + 1], "1.75");
      expect(cells[cells.indexOf("Avg points/round (with J♦)") + 1], "1.33");
    });

    testWidgets("spades: the made/attempted slash strings and precisions",
        (tester) async {
      await pumpStats(tester, seeded());
      selectMatch(tester, GameType.spades);
      await tester.pumpAndSettle();
      final cells = tableCells(tester);
      expect(cells[cells.indexOf("Bids made/attempted") + 1], "9/8");
      expect(cells[cells.indexOf("Nil made/attempted") + 1], "13/12");
      expect(cells[cells.indexOf("Opp. bids made/attempted") + 1], "17/16");
      expect(cells[cells.indexOf("Opp. nil made/attempted") + 1], "21/20");
      expect(cells[cells.indexOf("Average bid") + 1], "12.50");
      expect(cells[cells.indexOf("Average bags") + 1], "1.83");
      expect(cells[cells.indexOf("Opp. average bid") + 1], "1.13");
      expect(cells[cells.indexOf("Opp. average bags") + 1], "3.17");
      expect(cells[cells.indexOf("Average points/match") + 1], "1.0");
      expect(cells[cells.indexOf("Opp. average points/match") + 1], "4.7");
    });

    testWidgets("ohHell: Bids made/attempted = numBidsMade/numRounds",
        (tester) async {
      await pumpStats(tester, seeded());
      selectMatch(tester, GameType.ohHell);
      await tester.pumpAndSettle();
      final cells = tableCells(tester);
      expect(cells[cells.indexOf("Bids made/attempted") + 1], "11/3");
    });
  });

  group("'--' fallbacks on empty stats (every denominator 0)", () {
    testWidgets("hearts empty: three null averages show '--'", (tester) async {
      await pumpStats(tester, InMemoryStatsStore());
      // Average points/match, Avg points/round (no J♦), Avg points/round (with J♦).
      expect(find.text("--"), findsNWidgets(3));
    });

    testWidgets("spades empty: six null averages show '--', counts are '0/0'",
        (tester) async {
      await pumpStats(tester, InMemoryStatsStore());
      selectMatch(tester, GameType.spades);
      await tester.pumpAndSettle();
      expect(find.text("--"), findsNWidgets(6));
      expect(find.text("0/0"), findsNWidgets(4));
    });

    testWidgets("ohHell empty: no averages, bids show 0/0 and no '--'",
        (tester) async {
      await pumpStats(tester, InMemoryStatsStore());
      selectMatch(tester, GameType.ohHell);
      await tester.pumpAndSettle();
      expect(find.text("--"), findsNothing);
      expect(find.text("0/0"), findsOneWidget);
    });
  });

  group("tamper self-tests (scratch copies under build/stats-dialog)", () {
    final tamperDir = Directory("build/stats-dialog");

    // stats_dialog.dart imports 'common.dart', 'common_ui.dart' and
    // 'hearts/hearts_stats.dart' relatively; rewrite them to package: so the
    // scratch copies compile from build/stats-dialog/.
    String packageImports(String src) => src
        .replaceAll("import 'common.dart';",
            "import 'package:scum_with_friends/common.dart';")
        .replaceAll("import 'common_ui.dart';",
            "import 'package:scum_with_friends/common_ui.dart';")
        .replaceAll("import 'hearts/hearts_stats.dart';",
            "import 'package:scum_with_friends/hearts/hearts_stats.dart';");

    setUpAll(() {
      if (tamperDir.existsSync()) tamperDir.deleteSync(recursive: true);
      tamperDir.createSync(recursive: true);
      final cleanSrc =
          packageImports(File("lib/stats_dialog.dart").readAsStringSync());

      void write(String name, String content) =>
          File("${tamperDir.path}/$name").writeAsStringSync(content);

      write("stats_dialog_clean.dart", cleanSrc);

      // Tamper 1: drop the hearts average-points "--" fallback.
      final dash = cleanSrc.replaceAll(
          'statsTableRow("Average points/match", avgPointsPerMatch?.toStringAsFixed(1) ?? "--"),',
          'statsTableRow("Average points/match", avgPointsPerMatch?.toStringAsFixed(1) ?? "-"),');
      expect(dash, isNot(cleanSrc),
          reason: "the '--' fallback tamper did not actually modify the source");
      write("stats_dialog_dash.dart", dash);

      // Tamper 2: widen -> narrow the with-J♦ average precision (2 -> 1).
      final fixed = cleanSrc.replaceAll(
          'statsTableRow("Avg points/round (with J♦)", avgPointsPerRoundWithJd?.toStringAsFixed(2) ?? "--"),',
          'statsTableRow("Avg points/round (with J♦)", avgPointsPerRoundWithJd?.toStringAsFixed(1) ?? "--"),');
      expect(fixed, isNot(cleanSrc),
          reason: "the toStringAsFixed(2) tamper did not modify the source");
      write("stats_dialog_fixed1.dart", fixed);

      // Tamper 3: the ohHell branch no longer matches -> falls to SizedBox.
      final branch = cleanSrc.replaceAll(
          "selectedMatchType == GameType.ohHell ?",
          "selectedMatchType == GameType.bridge ?");
      expect(branch, isNot(cleanSrc),
          reason: "the selectedMatchType branch flip did not modify the source");
      write("stats_dialog_branch.dart", branch);

      // Tamper 4: swap the Q♠/J♦ row labels.
      final qsjd = cleanSrc
          .replaceAll('statsTableRow("Q♠ taken", stats.numQsTaken.toString()),',
              'statsTableRow("J♦ taken", stats.numQsTaken.toString()),')
          .replaceAll('statsTableRow("J♦ taken", stats.numJdTaken.toString()),',
              'statsTableRow("Q♠ taken", stats.numJdTaken.toString()),');
      expect(qsjd, isNot(cleanSrc),
          reason: "the Q♠/J♦ label swap did not modify the source");
      write("stats_dialog_qsjd.dart", qsjd);

      // Tamper 5: rename the "Statistics" title.
      final title = cleanSrc.replaceAll('"Statistics",', '"Match results",');
      expect(title, isNot(cleanSrc),
          reason: "the title tamper did not modify the source");
      write("stats_dialog_title.dart", title);

      // A single verify_test.dart that imports every tampered copy and runs the
      // original test's pinned expects against each. Every expect below is what
      // the clean test asserts; running it against a tampered copy must make at
      // least one expect fail.
      write("verify_test.dart", r'''
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:scum_with_friends/common.dart';
import 'package:scum_with_friends/common_ui.dart';
import 'package:scum_with_friends/hearts/hearts_stats.dart';
import 'package:scum_with_friends/ohhell/ohhell_stats.dart';
import 'package:scum_with_friends/spades/spades_stats.dart';
import 'package:scum_with_friends/stats/stats_store.dart';

import 'stats_dialog_dash.dart' as dash;
import 'stats_dialog_fixed1.dart' as fixed1;
import 'stats_dialog_branch.dart' as branch;
import 'stats_dialog_qsjd.dart' as qsjd;
import 'stats_dialog_title.dart' as title;

Layout makeLayout() => Layout()
  ..displaySize = const Size(800, 600)
  ..playerHeight = 80
  ..padding = EdgeInsets.zero;

// The same fixture values test/stats/stats_store_test.dart uses.
HeartsStats heartsFixture() => HeartsStats(
      numMatches: 1, matchesWon: 2, matchesTied: 3, totalMatchPointsTaken: 4,
      numRounds: 10, numRoundsWithJdRule: 6,
      totalRoundPointsTakenWithoutJdRule: 7, totalRoundPointsTakenWithJdRule: 8,
      numQsTaken: 9, numJdTaken: 10, numMoonShoots: 11, numOpponentMoonShoots: 12,
    );
SpadesStats spadesFixture() => SpadesStats(
      numMatches: 3, matchesWon: 1, matchesTied: 2, totalMatchPoints: 3,
      numBagPenalties: 4, numRounds: 5, numRoundsWithBagsEnabled: 6,
      totalRoundPoints: 7, numBidsAttempted: 8, numBidsMade: 9, totalBids: 100,
      totalBagsTaken: 11, numNilBidsAttempted: 12, numNilBidsMade: 13,
      totalOpponentMatchPoints: 14, totalOpponentRoundPoints: 15,
      numOpponentBidsAttempted: 16, numOpponentBidsMade: 17,
      totalOpponentBids: 18, totalOpponentBagsTaken: 19,
      numOpponentNilBidsAttempted: 20, numOpponentNilBidsMade: 21,
    );
OhHellStats ohHellFixture() => OhHellStats(
      numMatches: 9, matchesWon: 1, matchesTied: 2, numRounds: 3, numBidsMade: 11,
    );

StatsStore seeded() {
  final store = InMemoryStatsStore();
  store.writeHeartsStats(heartsFixture());
  store.writeSpadesStats(spadesFixture());
  store.writeOhHellStats(ohHellFixture());
  return store;
}

List<String> tableCells(WidgetTester tester) => tester
    .widgetList<Text>(find.descendant(of: find.byType(Table), matching: find.byType(Text)))
    .map((t) => t.data ?? t.textSpan!.toPlainText())
    .toList();

const expectedHeartsCells = [
  "Matches played", "1",
  "Matches won", "2",
  "Matches tied", "3",
  "Average points/match", "4.0",
  "Rounds played (no J♦)", "4",
  "Avg points/round (no J♦)", "1.75",
  "Rounds played (with J♦)", "6",
  "Avg points/round (with J♦)", "1.33",
  "Q♠ taken", "9",
  "J♦ taken", "10",
  "Moon shoots", "11",
  "Opponent moon shoots", "12",
];

Future<void> pump(WidgetTester tester, Widget dialog) async {
  await tester.pumpWidget(MaterialApp(home: dialog));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets("dropped hearts '--' fallback breaks the hearts '--' count pin",
      (tester) async {
    await pump(tester, dash.StatsDialog(
        layout: makeLayout(), statsStore: InMemoryStatsStore(), onClose: () {}));
    // Original pin: empty hearts stats show exactly three "--" averages.
    expect(find.text("--"), findsNWidgets(3));
  });

  testWidgets("toStringAsFixed(2) -> (1) breaks the 1.33 average pin",
      (tester) async {
    await pump(tester, fixed1.StatsDialog(
        layout: makeLayout(), statsStore: seeded(), onClose: () {}));
    // Original pin: 8/6 renders as "1.33" (two decimals).
    expect(find.text("1.33"), findsOneWidget);
  });

  testWidgets("flipped ohHell branch breaks the Oh Hell table pin",
      (tester) async {
    await pump(tester, branch.StatsDialog(
        layout: makeLayout(), statsStore: seeded(), onClose: () {}));
    tester.widget<GameTypeDropdown>(find.byType(GameTypeDropdown))
        .onChanged(GameType.ohHell);
    await tester.pumpAndSettle();
    // Original pin: Oh Hell shows the Bids made/attempted row.
    expect(find.text("Bids made/attempted"), findsOneWidget);
  });

  testWidgets("swapped Q/J labels break the hearts cell-list pin", (tester) async {
    await pump(tester, qsjd.StatsDialog(
        layout: makeLayout(), statsStore: seeded(), onClose: () {}));
    // Original pin: the exact hearts cell list, Q/label/value pairs included.
    expect(tableCells(tester), equals(expectedHeartsCells));
  });

  testWidgets("renamed title breaks the Statistics pin", (tester) async {
    await pump(tester, title.StatsDialog(
        layout: makeLayout(), statsStore: seeded(), onClose: () {}));
    // Original pin: the dialog is titled "Statistics".
    expect(find.text("Statistics"), findsOneWidget);
  });
}
''');
    });

    tearDownAll(() {
      if (tamperDir.existsSync()) tamperDir.deleteSync(recursive: true);
    });

    test("every tamper makes the matching original expect fail", () {
      final flutter = File(
          "${Platform.environment['FLUTTER_ROOT'] ?? '/home/rhy/flutter'}/bin/flutter");
      expect(flutter.existsSync(), isTrue, reason: "flutter binary not found");
      final result = Process.runSync(
        flutter.path,
        ["test", "--reporter=expanded", "build/stats-dialog/verify_test.dart"],
        stdoutEncoding: utf8,
        stderrEncoding: utf8,
      );
      final out = (result.stdout as String) + (result.stderr as String);
      expect(result.exitCode, isNot(0),
          reason: "tampered copies must break the original pins; output:\n$out");
      // Each of the five tampered pins must fail (flutter test prints "<name> [E]").
      for (final label in [
        "dropped hearts '--' fallback breaks the hearts '--' count pin",
        "toStringAsFixed(2) -> (1) breaks the 1.33 average pin",
        "flipped ohHell branch breaks the Oh Hell table pin",
        "swapped Q/J labels break the hearts cell-list pin",
        "renamed title breaks the Statistics pin",
      ]) {
        expect(out, contains("$label [E]"),
            reason: "verify test did not fail '$label'; output:\n$out");
      }
    });
  });
}
