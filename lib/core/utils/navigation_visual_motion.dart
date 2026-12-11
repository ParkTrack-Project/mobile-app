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

  double get length => _meters.last;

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

typedef NavigationPose = ({Point point, RouteMatch? match});

/// One transition from the last displayed pose. Route-bound samples carry
/// their segment through rendering, so a crossing cannot rematch the marker.
class NavigationPoseMotion {
  NavigationPoseMotion({
    required this.start,
    required this.target,
    required this.route,
    required NavigationMotionPolicy policy,
    CursorForecast? forecast,
  }) {
    final from = start.match;
    final to = target.match;
    if (route != null && to != null) {
      _targetMeters = route!.progressAt(to);
      if (from != null) {
        final origin = route!.progressAt(from);
        final chord = navDistanceM(start.point, target.point);
        // A confirmed global rematch is a geographic correction. Traversing
        // the intervening route would visualize movement that never occurred.
        if ((_targetMeters - origin).abs() <= math.max(25, 2.5 * chord)) {
          _startMeters = origin;
        }
      }
    }

    final forecastMeters =
        forecast == null || !policy.allowForecast || to == null
        ? 0.0
        : NavigationMotionPath(forecast.path).length;
    _endMeters = _targetMeters + forecastMeters;
    if (forecastMeters > 0) {
      _forecastDuration = forecast!.duration;
      final origin = _startMeters;
      if (origin != null && origin > _targetMeters && origin <= _endMeters) {
        _forecastDuration *= (_endMeters - origin) / forecastMeters;
        _targetMeters = origin;
      }
    }
    if (start.point != target.point) {
      _correctionDuration = policy.correction;
    }
    if (_startMeters == _targetMeters && _forecastDuration > Duration.zero) {
      _correctionDuration = Duration.zero;
    }
    if (_startMeters == null && _correctionDuration > Duration.zero) {
      _direct = NavigationMotionPath([start.point, target.point]);
    }
  }

  final NavigationPose start;
  final NavigationPose target;
  final PreparedRoute? route;
  double? _startMeters;
  double _targetMeters = 0;
  late final double _endMeters;
  Duration _correctionDuration = Duration.zero;
  Duration _forecastDuration = Duration.zero;
  NavigationMotionPath? _direct;

  Duration get duration => _correctionDuration + _forecastDuration;

  RouteMatch? get tail {
    final match = target.match;
    if (match == null || route == null) return null;
    return route!.matchAtProgress(
      math.max(_startMeters ?? _targetMeters, _endMeters),
      hintSegment: match.segment,
    );
  }

  NavigationPose sample(double fraction) {
    if (fraction <= 0 && duration > Duration.zero) return start;
    final elapsed = fraction * duration.inMicroseconds;
    final correction = _correctionDuration.inMicroseconds;
    if (elapsed < correction) {
      final t = elapsed / correction;
      if (_direct case final direct?) {
        return (point: direct.pointAt(t), match: null);
      }
      final origin = _startMeters!;
      return _at(origin + (_targetMeters - origin) * t);
    }
    final forecast = _forecastDuration.inMicroseconds;
    if (forecast == 0) return target;
    final t = ((elapsed - correction) / forecast).clamp(0.0, 1.0);
    return _at(_targetMeters + (_endMeters - _targetMeters) * t);
  }

  NavigationPose _at(double meters) {
    final match = route!.matchAtProgress(
      meters,
      hintSegment: target.match!.segment,
    );
    return (point: match.projectedPoint, match: match);
  }
}
