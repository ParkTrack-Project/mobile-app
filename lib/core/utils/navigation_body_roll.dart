import 'dart:math' as math;

import 'nav_math.dart';

/// Converts matched course changes into a roll target for the visual marker.
/// Map camera heading and interpolated marker positions are outside this model.
class NavigationBodyRoll {
  static const timeout = Duration(milliseconds: 2400);
  static const maxRadians = 6 * math.pi / 180;
  static const _minimumMovingKmh = 4.0;
  static const _minimumCourseChange = 3.0;
  static const _minimumIntervalSeconds = .15;

  PreparedRoute? _route;
  int? _fix;
  double _heading = 0;
  double _bearing = 0;
  double _remaining = 0;
  double _speed = 0;
  double _angularVelocity = 0;
  double _roll = 0;

  void reset() {
    _route = null;
    _fix = null;
    _speed = 0;
    _angularVelocity = 0;
    _roll = 0;
  }

  double observe({
    required int? fixMicros,
    required double speedKmh,
    required double headingDegrees,
    required PreparedRoute? route,
    required RouteMatch? match,
    required bool reliable,
  }) {
    if (!reliable ||
        fixMicros == null ||
        route == null ||
        match == null ||
        match.segment < 0 ||
        match.segment >= route.points.length - 1 ||
        !match.distanceFromRoute.isFinite ||
        match.distanceFromRoute > 15 ||
        !headingDegrees.isFinite ||
        !speedKmh.isFinite ||
        speedKmh < _minimumMovingKmh) {
      reset();
      return 0;
    }
    if (!identical(_route, route)) reset();
    final lastFix = _fix;
    if (lastFix != null && fixMicros <= lastFix) return _roll;

    final bearing = navBearingDeg(
      route.points[match.segment],
      route.points[match.segment + 1],
    );
    final remaining = route.remainingDistance(match);
    if (!bearing.isFinite || !remaining.isFinite) {
      reset();
      return 0;
    }
    final elapsed = lastFix == null
        ? 0.0
        : (fixMicros - lastFix) / Duration.microsecondsPerSecond;
    final distance = _remaining - remaining;
    final headingChange = _signedTurn(_heading, headingDegrees);
    final routeChange = _signedTurn(_bearing, bearing);
    _route = route;
    _fix = fixMicros;
    _heading = headingDegrees;
    _bearing = bearing;
    _remaining = remaining;

    if (elapsed < _minimumIntervalSeconds ||
        elapsed > timeout.inMilliseconds / 1000) {
      _speed = speedKmh;
      _angularVelocity = 0;
      return _roll = 0;
    }
    _speed += (speedKmh - _speed) * (1 - math.exp(-elapsed / 1.2));
    final maxProgress = math.max(18.0, 2.5 * _speed / 3.6 * elapsed);
    if (distance < .7 ||
        distance > maxProgress ||
        headingChange.abs() < _minimumCourseChange ||
        routeChange.abs() < _minimumCourseChange ||
        headingChange.sign != routeChange.sign) {
      _angularVelocity = 0;
      return _roll = 0;
    }

    final confirmedTurn = math.min(headingChange.abs(), routeChange.abs());
    final angularVelocity = headingChange.sign * confirmedTurn / elapsed;
    if (_angularVelocity.sign != angularVelocity.sign) _angularVelocity = 0;
    _angularVelocity +=
        (angularVelocity - _angularVelocity) * (1 - math.exp(-elapsed / .45));
    final turnRate = (_angularVelocity / 27).clamp(-1.0, 1.0);
    final speedScale = (_speed / 28).clamp(0.0, 1.0);
    // Scene X points right, and a negative roll lowers the right edge.
    return _roll = -turnRate * speedScale * maxRadians;
  }
}

double _signedTurn(double from, double to) => (to - from + 540) % 360 - 180;
