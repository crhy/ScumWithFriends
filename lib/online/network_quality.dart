import 'online_call.dart';

/// The per-peer link numbers a [NetworkQualityEvaluator] reads. Every field is
/// nullable: a platform whose stats omit a number leaves it null, and the
/// evaluator simply judges quality on whatever it can see.
class PeerLinkStats {
  /// Candidate-pair round-trip time in milliseconds (higher is worse).
  final double? roundTripMs;

  /// Fraction of inbound RTP packets lost, 0..1 (higher is worse).
  final double? lostFraction;

  /// Candidate-pair available outgoing bitrate in bits/second (lower is worse).
  final double? availableBitrateBps;

  const PeerLinkStats({
    this.roundTripMs,
    this.lostFraction,
    this.availableBitrateBps,
  });
}

/// Maps one peer's live link numbers to a stable good/fair/poor/unknown word.
///
/// A single raw sample is ranked by thresholds (worst signal wins). The word
/// that is actually shown is smoothed by an exponential moving average of the
/// sample rank plus two-sided thresholds, so a word never jumps on one bad
/// sample and a recovered link must improve for a sustained while before it
/// reads `good`. Flapping links therefore settle on the honest worse word
/// rather than flickering `good`.
class NetworkQualityEvaluator {
  // Thresholds for one raw sample. Audio is Opus (~a few dozen kbps), so a
  // link that can carry well over that is not bitstarved.
  static const double goodRoundTripMs = 150;
  static const double fairRoundTripMs = 400;
  static const double goodLostFraction = 0.02;
  static const double fairLostFraction = 0.08;
  static const double goodBitrateBps = 48000;
  static const double fairBitrateBps = 16000;

  // Rank -> score.
  static const double _scoreGood = 2;
  static const double _scoreFair = 1;
  static const double _scorePoor = 0;

  // Moving-average weight and two-sided display bands (enter/leave), so the
  // shown word has hysteresis. A single bad sample barely moves the average
  // (small alpha) and the hold band keeps the word steady; a flapping link
  // averages into the middle/fair band and never reads `good`.
  static const double _alpha = 0.3;
  static const double _goodFloor = 1.6; // must reach this to read `good`
  static const double _goodHold = 1.3; // stays `good` while at or above this
  static const double _poorHold = 0.5; // stays `poor` while at or below this
  static const double _poorFloor = 0.4; // must drop to this to read `poor`

  NetworkQuality _current = NetworkQuality.unknown;
  double? _score;

  NetworkQuality get current => _current;

  /// Rank one sample by thresholds; the worst known signal decides.
  static NetworkQuality rankSample({
    double? roundTripMs,
    double? lostFraction,
    double? availableBitrateBps,
  }) {
    var known = false;
    var worst = NetworkQuality.good;
    void note(NetworkQuality q) {
      known = true;
      if (q.index < worst.index) worst = q;
    }

    if (roundTripMs != null) {
      note(
        roundTripMs <= goodRoundTripMs
            ? NetworkQuality.good
            : roundTripMs <= fairRoundTripMs
                ? NetworkQuality.fair
                : NetworkQuality.poor,
      );
    }
    if (lostFraction != null) {
      note(
        lostFraction <= goodLostFraction
            ? NetworkQuality.good
            : lostFraction <= fairLostFraction
                ? NetworkQuality.fair
                : NetworkQuality.poor,
      );
    }
    if (availableBitrateBps != null) {
      note(
        availableBitrateBps >= goodBitrateBps
            ? NetworkQuality.good
            : availableBitrateBps >= fairBitrateBps
                ? NetworkQuality.fair
                : NetworkQuality.poor,
      );
    }
    return known ? worst : NetworkQuality.unknown;
  }

  /// Feed one sample; returns the word to show now. Unknown samples leave the
  /// last good reading untouched (the link is still being measured).
  NetworkQuality update(PeerLinkStats stats) {
    final sample = rankSample(
      roundTripMs: stats.roundTripMs,
      lostFraction: stats.lostFraction,
      availableBitrateBps: stats.availableBitrateBps,
    );
    if (sample == NetworkQuality.unknown) return _current;

    final target = sample == NetworkQuality.good
        ? _scoreGood
        : sample == NetworkQuality.fair
            ? _scoreFair
            : _scorePoor;
    _score = _score == null ? target : _alpha * target + (1 - _alpha) * _score!;
    _current = _display(_score!, _current);
    return _current;
  }

  /// Two-sided bands: entering `good` needs [_goodFloor] but leaving it only
  /// needs to drop below [_goodHold]; entering `poor` needs [_poorFloor] but
  /// leaving it only needs to climb above [_poorHold]. This is the hysteresis.
  static NetworkQuality _display(double score, NetworkQuality previous) {
    if (previous == NetworkQuality.good) {
      if (score >= _goodHold) return NetworkQuality.good;
    } else if (previous == NetworkQuality.poor) {
      if (score <= _poorHold) return NetworkQuality.poor;
    }
    if (score >= _goodFloor) return NetworkQuality.good;
    if (score <= _poorFloor) return NetworkQuality.poor;
    return NetworkQuality.fair;
  }
}
