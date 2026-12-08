import 'dart:math' as math;

import 'nav_math.dart';

/// Supplies a zoom target to the existing navigation follow camera.
class AdaptiveNavigationZoom {
  static const maximumFixAge = Duration(seconds: 5);
  static const _updateInterval = Duration(milliseconds: 450);
  static const _filterTime = Duration(milliseconds: 900);
  static const _speedFilterReset = Duration(seconds: 5);
  static const _minimumZoomChange = .16;
  static const _maximumZoomStep = .66;
  static const _overviewSpeedKmh = 35.0;
  static const _maximumOverviewSpeedKmh = 95.0;
  static const _maximumZoomOut = 1.15;
  static const _maximumZoomIn = 2.45;

  Duration? _lastFix;
  Duration? _lastChange;
  double _filteredSpeed = 0;
  double? _target;

  double update({
    required Duration? fixTime,
    required double speedKmh,
    required NavTurn? nextTurn,
    required double? followingTurnSpacing,
    required double viewportHeight,
    required bool available,
    required double neutralZoom,
  }) {
    if (!available || fixTime == null || !speedKmh.isFinite || speedKmh < 0) {
      reset();
      return neutralZoom;
    }
    final previousFix = _lastFix;
    if (previousFix != null && fixTime < previousFix) {
      return _target ?? neutralZoom;
    }
    final elapsed = previousFix == null
        ? _speedFilterReset
        : fixTime - previousFix;
    _lastFix = fixTime;
    final speedWeight = elapsed >= _speedFilterReset
        ? 1.0
        : 1 - math.exp(-elapsed.inMicroseconds / _filterTime.inMicroseconds);
    _filteredSpeed += (speedKmh - _filteredSpeed) * speedWeight;

    final lastChange = _lastChange;
    if (lastChange != null && fixTime - lastChange < _updateInterval) {
      return _target ?? neutralZoom;
    }

    final overview =
        ((_filteredSpeed - _overviewSpeedKmh) /
                (_maximumOverviewSpeedKmh - _overviewSpeedKmh))
            .clamp(0, 1);
    var zoomOffset = _maximumZoomOut * -overview;
    final turnDistance = nextTurn?.distanceMeters;
    if (nextTurn != null &&
        nextTurn.direction != TurnDirection.straight &&
        turnDistance != null &&
        turnDistance.isFinite &&
        turnDistance >= 0) {
      final complexity = switch (nextTurn.direction) {
        TurnDirection.uTurn => 1.0,
        TurnDirection.left || TurnDirection.right => .85,
        TurnDirection.slightLeft || TurnDirection.slightRight => .52,
        TurnDirection.arrive => .45,
        TurnDirection.straight => 0.0,
      };
      final adjacentTurn =
          followingTurnSpacing != null && followingTurnSpacing < 110;
      final approachDistance =
          (175 + _filteredSpeed * .75 + (adjacentTurn ? 12 : 0)).clamp(
            175.0,
            245.0,
          );
      final approach =
          ((approachDistance - turnDistance) / (approachDistance - 38)).clamp(
            0,
            1,
          );
      final detail = approach * approach * (3 - 2 * approach);
      final availableHeight = (viewportHeight / 420).clamp(.74, 1.12);
      final close =
          _maximumZoomIn *
          math.min(1, complexity + (adjacentTurn ? .12 : 0)) *
          availableHeight;
      zoomOffset += (close - zoomOffset) * detail;
    }
    final candidate = neutralZoom + zoomOffset;
    if (_target == null ||
        (candidate - _target!).abs() >= _minimumZoomChange ||
        (nextTurn == null &&
            _target! > neutralZoom &&
            (candidate - _target!).abs() > .001)) {
      final previous = _target;
      _target = previous == null
          ? candidate
          : candidate.clamp(
              previous - _maximumZoomStep,
              previous + _maximumZoomStep,
            );
      _lastChange = fixTime;
    }
    return _target!;
  }

  void reset() {
    _lastFix = null;
    _lastChange = null;
    _filteredSpeed = 0;
    _target = null;
  }
}
