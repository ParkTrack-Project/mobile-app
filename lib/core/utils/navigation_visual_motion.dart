import 'dart:math' as math;

import 'package:yandex_mapkit/yandex_mapkit.dart';

import 'nav_math.dart';

/// Visual-only policy derived from accepted navigation fixes.
class NavigationMotionPolicy {
  const NavigationMotionPolicy._(
    this.correction,
    this.jitterMeters,
    this.allowForecast,
  );

  static const snap = NavigationMotionPolicy._(Duration.zero, 0, false);
  static const _nominalGap = Duration(milliseconds: 650);
  static const _maximumGap = Duration(seconds: 3);
  static const _minimumCorrectionMilliseconds = 150;
  static const _maximumCorrectionMilliseconds = 600;
  static const _stationarySpeedKmh = 2.0;
  static const _stationaryJitterMeters = 3.0;
  static const _maximumDirectMotionMeters = 16.0;

  factory NavigationMotionPolicy.forFix({
    required int? fixTime,
    required int? previousFixTime,
    required double distanceMeters,
    required double speedKmh,
    required bool sameRoute,
    required bool matchedPath,
    bool? stationary,
  }) {
    if (!sameRoute ||
        fixTime == null ||
        !distanceMeters.isFinite ||
        !speedKmh.isFinite ||
        speedKmh < 0) {
      return snap;
    }
    final elapsed = previousFixTime == null
        ? _nominalGap
        : Duration(microseconds: fixTime - previousFixTime);
    if (elapsed <= Duration.zero) return snap;
    final plausibleTravel = speedKmh / 3.6 * elapsed.inMicroseconds / 1000000;
    final threshold = matchedPath
        ? math.max(16, 8 + 2.2 * plausibleTravel)
        : _maximumDirectMotionMeters;
    if (distanceMeters > math.max(threshold, 65)) return snap;

    final stopped = stationary ?? speedKmh < _stationarySpeedKmh;
    final milliseconds =
        (elapsed.inMilliseconds * (.72 + math.min(speedKmh, 100) / 500))
            .round()
            .clamp(
              _minimumCorrectionMilliseconds,
              _maximumCorrectionMilliseconds,
            );
    return NavigationMotionPolicy._(
      Duration(milliseconds: milliseconds),
      stopped ? _stationaryJitterMeters : 0,
      !stopped && elapsed <= _maximumGap,
    );
  }

  final Duration correction;
  final double jitterMeters;
  final bool allowForecast;
}

/// Caches path distances once per fix instead of rebuilding them on each frame.
class NavigationMotionPath {
  NavigationMotionPath(this.points) : _meters = _distances(points);

  final List<Point> points;
  final List<double> _meters;

  static List<double> _distances(List<Point> points) {
    var distance = 0.0;
    return [
      0,
      for (var i = 1; i < points.length; i++)
        distance += navDistanceM(points[i - 1], points[i]),
    ];
  }

  Point pointAt(double progress) => _sample(progress).point;

  List<Point> tailAt(double progress) {
    final sample = _sample(progress);
    return [sample.point, ...points.skip(sample.nextIndex)];
  }

  ({Point point, int nextIndex}) _sample(double progress) {
    final distance = progress.clamp(0, 1) * _meters.last;
    if (distance >= _meters.last) {
      return (point: points.last, nextIndex: points.length);
    }
    var first = 1;
    var last = _meters.length - 1;
    while (first < last) {
      final middle = (first + last) ~/ 2;
      if (_meters[middle] <= distance) {
        first = middle + 1;
      } else {
        last = middle;
      }
    }
    final start = points[first - 1];
    final end = points[first];
    final t =
        (distance - _meters[first - 1]) / (_meters[first] - _meters[first - 1]);
    final delta = (end.longitude - start.longitude + 540) % 360 - 180;
    return (
      point: Point(
        latitude: start.latitude + (end.latitude - start.latitude) * t,
        longitude: (start.longitude + delta * t + 540) % 360 - 180,
      ),
      nextIndex: first,
    );
  }
}
