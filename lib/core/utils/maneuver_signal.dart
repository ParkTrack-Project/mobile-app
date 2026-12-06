import 'dart:math' show max, min;

import 'nav_math.dart';

typedef SignalCommand = ({int decision, String side});
typedef SignalIntersection = ({
  double remaining,
  bool left,
  bool right,
  String? side,
  double leadSeconds,
});

ManeuverSignalTracker? buildManeuverSignalTracker(
  PreparedRoute route,
  List<dynamic> topology,
) {
  final intersections = <SignalIntersection>[];
  for (final item in topology) {
    if (item case [
      final num position,
      final bool left,
      final bool right,
      final String? side,
      final num lead,
    ]) {
      final remaining = route.remainingAtRoutePosition(position.toDouble());
      if (remaining == null ||
          (side != null && side != 'left' && side != 'right') ||
          !lead.isFinite ||
          lead < 0 ||
          lead > 5) {
        return null;
      }
      intersections.add((
        remaining: remaining,
        left: left,
        right: right,
        side: side,
        leadSeconds: lead.toDouble(),
      ));
    } else {
      return null;
    }
  }
  return intersections.isEmpty ? null : ManeuverSignalTracker(intersections);
}

typedef _Decision = ({
  double remaining,
  double leadSeconds,
  String? side,
  double? priorOpportunity,
  double? precedingManeuver,
});

class ManeuverSignalTracker {
  ManeuverSignalTracker(List<SignalIntersection> intersections) {
    double? left;
    double? right;
    double? precedingManeuver;
    final sorted = [...intersections]
      ..sort((a, b) => b.remaining.compareTo(a.remaining));
    for (final intersection in sorted) {
      final (:remaining, :side, :leadSeconds, left: _, right: _) = intersection;
      if (leadSeconds > 0) {
        _decisions.add((
          remaining: remaining,
          leadSeconds: leadSeconds,
          side: side,
          priorOpportunity: side == 'left' ? left : right,
          precedingManeuver: precedingManeuver,
        ));
        precedingManeuver = remaining;
      }
      if (intersection.left) left = remaining;
      if (intersection.right) right = remaining;
    }
  }

  static const _maxLeadSeconds = 10.0;
  static const _passedMarginMeters = 5.0;
  static const _minimumSpeedMps = .8;
  static const _speedSmoothingMs = 450.0;
  static const _maxSampleGapMs = 3000;
  static const _hysteresisSeconds = .8;

  final _decisions = <_Decision>[];
  int _next = 0;
  int? _previousSample;
  double _speed = 0;
  SignalCommand? _active;

  SignalCommand? update({
    required double remaining,
    required double speedMps,
    required double speedAccuracy,
    required int sampleMilliseconds,
    required bool reliable,
    double positionAccuracy = 0,
  }) {
    if (!reliable ||
        !remaining.isFinite ||
        !speedMps.isFinite ||
        speedMps < _minimumSpeedMps ||
        !speedAccuracy.isFinite ||
        speedAccuracy < 0 ||
        speedAccuracy > max(2.0, speedMps * .35)) {
      _previousSample = null;
      return _active = null;
    }

    final previousTime = _previousSample;
    final elapsed = previousTime == null
        ? 0
        : sampleMilliseconds - previousTime;
    if (previousTime != null && elapsed <= 0) return _active;
    _previousSample = sampleMilliseconds;
    if (elapsed == 0 || elapsed > _maxSampleGapMs) {
      _speed = speedMps;
      return _active = null;
    }
    _speed += (speedMps - _speed) * elapsed / (_speedSmoothingMs + elapsed);

    while (_next < _decisions.length &&
        remaining <= _decisions[_next].remaining) {
      _next++;
    }
    if (_next == _decisions.length) return _active = null;
    final candidate = _decisions[_next];
    final side = candidate.side;
    final passingMargin = _passedMarginMeters + max(0, positionAccuracy);
    if (side == null ||
        _stillApproaching(
          remaining,
          candidate.priorOpportunity,
          passingMargin,
        ) ||
        _stillApproaching(
          remaining,
          candidate.precedingManeuver,
          passingMargin,
        )) {
      return _active = null;
    }

    final distance = remaining - candidate.remaining;
    final reliableSpeed = min(_speed, speedMps) - speedAccuracy * .5;
    if (reliableSpeed < _minimumSpeedMps) return _active = null;
    final eta = distance / reliableSpeed;
    final lead =
        candidate.leadSeconds +
        (_active?.decision == _next ? _hysteresisSeconds : 0);
    if (eta > _maxLeadSeconds || eta > lead) return _active = null;
    return _active = (decision: _next, side: side);
  }

  bool _stillApproaching(double remaining, double? point, double margin) =>
      point != null && remaining >= point - margin;
}
