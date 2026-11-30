import 'package:flutter_test/flutter_test.dart';
import 'package:scum_with_friends/cards/card.dart';

// Guards the never-tested parsing/comparison helpers of lib/cards/card.dart:
// Suit.fromChar, Rank.fromChar, isHigherThan, isLowerThan, nextHigherRank,
// nextLowerRank, sortedCardsInSuit. Pins what the code measures at HEAD 3aec010.
// Does NOT touch the identity/toString surface guarded by card_test.dart.
void main() {
  group('Suit.fromChar', () {
    test('maps ASCII and symbol chars to the same suit', () {
      expect(Suit.fromChar('C'), Suit.clubs);
      expect(Suit.fromChar('♣'), Suit.clubs);
      expect(Suit.fromChar('D'), Suit.diamonds);
      expect(Suit.fromChar('♦'), Suit.diamonds);
      expect(Suit.fromChar('H'), Suit.hearts);
      expect(Suit.fromChar('♥'), Suit.hearts);
      expect(Suit.fromChar('S'), Suit.spades);
      expect(Suit.fromChar('♠'), Suit.spades);
    });

    test('throws FormatException with exact message on junk input', () {
      expect(
        () => Suit.fromChar('X'),
        throwsA(isA<FormatException>().having(
          (e) => e.message,
          'message',
          'Unknown suit: X',
        )),
      );
    });
  });

  group('Rank.fromChar', () {
    test('maps single chars, the two-char 10, and digit ranks', () {
      expect(Rank.fromChar('A'), Rank.ace);
      expect(Rank.fromChar('K'), Rank.king);
      expect(Rank.fromChar('Q'), Rank.queen);
      expect(Rank.fromChar('J'), Rank.jack);
      expect(Rank.fromChar('T'), Rank.ten);
      expect(Rank.fromChar('10'), Rank.ten);
      expect(Rank.fromChar('9'), Rank.nine);
      expect(Rank.fromChar('2'), Rank.two);
    });

    test('throws FormatException with exact message on junk input', () {
      expect(
        () => Rank.fromChar('X'),
        throwsA(isA<FormatException>().having(
          (e) => e.message,
          'message',
          'Unknown rank: X',
        )),
      );
    });
  });

  group('isHigherThan / isLowerThan', () {
    test('isHigherThan is a pure enum-index comparison', () {
      expect(Rank.ace.isHigherThan(Rank.king), true);
      expect(Rank.king.isHigherThan(Rank.ace), false);
      expect(Rank.two.isHigherThan(Rank.two), false);
    });

    test('isLowerThan is a pure enum-index comparison', () {
      expect(Rank.two.isLowerThan(Rank.three), true);
      expect(Rank.three.isLowerThan(Rank.two), false);
      expect(Rank.two.isLowerThan(Rank.two), false);
    });
  });

  group('nextHigherRank / nextLowerRank', () {
    test('step one rank up and down', () {
      expect(Rank.king.nextHigherRank(), Rank.ace);
      expect(Rank.three.nextLowerRank(), Rank.two);
    });

    test('ace up runs off the top with RangeError', () {
      expect(() => Rank.ace.nextHigherRank(), throwsA(isA<RangeError>()));
    });

    test('two down runs off the bottom with RangeError', () {
      expect(() => Rank.two.nextLowerRank(), throwsA(isA<RangeError>()));
    });
  });

  group('sortedCardsInSuit', () {
    final cards = PlayingCard.cardsFromString('A♠ K♠ 2♥ 3♣ A♦ K♠');

    test('rank order is descending, suit filter applied, duplicates kept', () {
      expect(
        sortedCardsInSuit(cards, Suit.spades).map((c) => c.toString()).toList(),
        ['AS', 'KS', 'KS'],
      );
      expect(
        sortedCardsInSuit(cards, Suit.hearts).map((c) => c.toString()).toList(),
        ['2H'],
      );
    });

    test('returns empty for a suit with no cards', () {
      final hand = PlayingCard.cardsFromString('AS KS 2H');
      expect(sortedCardsInSuit(hand, Suit.diamonds), isEmpty);
      expect(sortedCardsInSuit(hand, Suit.clubs), isEmpty);
    });
  });
}
