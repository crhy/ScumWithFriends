import 'package:flutter/material.dart';
import 'package:scum_with_friends/cards/card.dart';

/// One playing card, drawn with the same artwork as the offline table.
class CardFace extends StatelessWidget {
  final String token;
  final double width;
  final bool raised;

  const CardFace(this.token, {super.key, this.width = 54, this.raised = false});

  @override
  Widget build(BuildContext context) {
    final card = PlayingCard.cardFromString(token);
    return AnimatedContainer(
      duration: const Duration(milliseconds: 150),
      width: width,
      height: width * 726 / 521,
      transform: Matrix4.translationValues(0, raised ? -width * 0.16 : 0, 0),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(width * 0.09),
        boxShadow: const [
          BoxShadow(color: Color(0x40000000), blurRadius: 4, offset: Offset(0, 2)),
        ],
      ),
      child: Image.asset(
        'assets/cards/solid/$card.webp',
        semanticLabel: card.symbolString(),
        filterQuality: FilterQuality.medium,
      ),
    );
  }
}

/// Several cards side by side, each covering most of the one before it.
class CardFan extends StatelessWidget {
  final List<String> tokens;
  final double width;

  /// How much of each covered card stays visible, as a fraction of its width.
  final double step;

  const CardFan(this.tokens, {super.key, this.width = 54, this.step = 0.42});

  @override
  Widget build(BuildContext context) => SizedBox(
    width: width * (1 + step * (tokens.length - 1)),
    height: width * 726 / 521,
    child: Stack(
      children: [
        for (final (i, token) in tokens.indexed)
          Positioned(left: width * step * i, child: CardFace(token, width: width)),
      ],
    ),
  );
}
