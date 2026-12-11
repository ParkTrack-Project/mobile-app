import 'dart:math' as math;

import 'nav_math.dart';

/// Supplies a tilt in degrees for the navigation follow camera.
class AdaptiveNavigationTilt {
  static const maximumFixAge = Duration(seconds: 5);
  static const _updateInterval = Duration(milliseconds: 700);
  static const _speedFilterTime = Duration(milliseconds: 1000);
  static const _minimumChange = 2.0;
  static const _maximumStep = 7.0;
  static const _maximumTilt = 38.0;
  static const _startingSpeed = 2.0;
  static const _maximumTiltSpeed = 88.0;

  Duration? _lastFix;
  Duration? _lastChange;
  double _speed = 0;
  double? _target;

  double update({
    required Duration? fixTime,
    required double speedKmh,
    required NavTurn? nextTurn,
    required double viewportHeight,
    required bool reliable,
  }) {
    if (!reliable ||
        fixTime == null ||
        !speedKmh.isFinite ||
        speedKmh < 0) {
      reset();
      return 0;
    }
    final previous = _lastFix;
    if (previous != null && fixTime < previous) return _target ?? 0;
    final elapsed = previous == null ? maximumFixAge : fixTime - previous;
    _lastFix = fixTime;
    final weight = elapsed >= maximumFixAge
        ? 1.0
        : 1 -
              math.exp(
                -elapsed.inMicroseconds / _speedFilterTime.inMicroseconds,
              );
    _speed += (speedKmh - _speed) * weight;

    final changedAt = _lastChange;
    if (changedAt != null && fixTime - changedAt < _updateInterval) {
      return _target!;
    }
    final pace =
        ((_speed - _startingSpeed) / (_maximumTiltSpeed - _startingSpeed))
            .clamp(0, 1);
    final viewport = (viewportHeight / 400).clamp(.65, 1);
    var candidate = _maximumTilt * math.sqrt(pace) * viewport;
    final distance = nextTurn?.distanceMeters;
    if (nextTurn != null &&
        distance != null &&
        distance.isFinite &&
        distance >= 0) {
      final complexity = switch (nextTurn.direction) {
        TurnDirection.uTurn => .92,
        TurnDirection.left || TurnDirection.right => .79,
        TurnDirection.slightLeft || TurnDirection.slightRight => .52,
        TurnDirection.arrive => .85,
        TurnDirection.straight => 0.0,
      };
      final approach = (175 + _speed * .75).clamp(175.0, 245.0);
      final proximity = ((approach - distance) / (approach - 38)).clamp(0, 1);
      candidate *= 1 - complexity * proximity * proximity * (3 - 2 * proximity);
    }
    final target = _target;
    if (target == null || (candidate - target).abs() >= _minimumChange) {
      _target = target == null
          ? candidate
          : candidate.clamp(target - _maximumStep, target + _maximumStep);
      _lastChange = fixTime;
    }
    return _target!;
  }

  void reset() {
    _lastFix = null;
    _lastChange = null;
    _speed = 0;
    _target = null;
  }
}
