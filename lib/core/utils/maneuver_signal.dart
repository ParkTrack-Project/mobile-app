import 'nav_math.dart';

enum SignalSide { left, right }

({bool amberOn, Duration timeToNextPhase}) maneuverSignalBlinkPhase(
  Duration elapsed,
) {
  // 90 flashes per minute have three half-cycles per second.
  const phasesPerSecond = 3;
  const microsPerSecond = Duration.microsecondsPerSecond;
  final elapsedMicros = elapsed.inMicroseconds;
  final phase = elapsedMicros * phasesPerSecond ~/ microsPerSecond;
  final nextPhaseMicros =
      ((phase + 1) * microsPerSecond + phasesPerSecond - 1) ~/ phasesPerSecond;
  return (
    amberOn: phase.isEven,
    timeToNextPhase: Duration(microseconds: nextPhaseMicros - elapsedMicros),
  );
}

typedef SignalCommand = ({int decision, SignalSide side});
typedef SignalIntersection = ({
  double position,
  bool left,
  bool right,
  String? maneuver,
  SignalSide? side,
});

List<SignalIntersection> parseSignalTopology(Object? data) {
  if (data is! List) return const [];
  final intersections = <SignalIntersection>[];
  for (final item in data) {
    if (item case [
      final num position,
      final bool left,
      final bool right,
      final String? maneuver,
      final String? side,
    ]) {
      if (!position.isFinite ||
          position <= (intersections.lastOrNull?.position ?? -1) ||
          position < 0 ||
          (side != null &&
              (!SignalSide.values.any((s) => s.name == side) ||
                  maneuver == null))) {
        return const [];
      }
      intersections.add((
        position: position.toDouble(),
        left: left,
        right: right,
        maneuver: maneuver,
        side: side == null ? null : SignalSide.values.byName(side),
      ));
    } else {
      return const [];
    }
  }
  return List.unmodifiable(intersections);
}

class ManeuverSignalTracker {
  ManeuverSignalTracker(
    PreparedRoute route,
    List<SignalIntersection> topology,
  ) {
    for (final intersection in topology) {
      final remaining = route.remainingAtRoutePosition(intersection.position);
      if (remaining == null || !remaining.isFinite) {
        _intersections.clear();
        return;
      }
      _intersections.add((intersection: intersection, remaining: remaining));
    }
    _advanceToManeuver(double.infinity);
  }

  final _intersections =
      <({SignalIntersection intersection, double remaining})>[];
  int _next = 0;
  SignalCommand? _active;

  SignalCommand? get command => _active;
  bool get hasTopology => _intersections.isNotEmpty;

  void updateFromManeuver(NavTurn? turn, int decision) {
    final side = switch (turn?.direction) {
      TurnDirection.left || TurnDirection.slightLeft => SignalSide.left,
      TurnDirection.right || TurnDirection.slightRight => SignalSide.right,
      TurnDirection.uTurn =>
        turn!.uTurnRight ? SignalSide.right : SignalSide.left,
      _ => null,
    };
    final distance = turn?.distanceMeters;
    if (side == null ||
        distance == null ||
        !distance.isFinite ||
        distance < 0) {
      _active = null;
    } else if (_active != (decision: decision, side: side)) {
      _active = distance <= 100 ? (decision: decision, side: side) : null;
    }
  }

  void _advanceToManeuver(double remaining) {
    while (_next < _intersections.length &&
        (_intersections[_next].intersection.maneuver == null ||
            _intersections[_next].remaining > remaining)) {
      _next++;
    }
  }

  void update({
    required double remaining,
    required double? speedMps,
    required bool reliableMatch,
    required bool applicable,
    required void Function(Map<String, Object?>)? trace,
  }) {
    var reason = 'topology_unavailable';
    double? distance;
    double? eta;
    SignalIntersection? intended;
    final earlierTurns = <double>[];
    final speed = speedMps != null && speedMps.isFinite && speedMps >= 0
        ? speedMps
        : null;
    if (!applicable) {
      _active = null;
      reason = 'maneuver_no_longer_applicable';
    } else if (_intersections.isNotEmpty) {
      if (reliableMatch) {
        // A small backward correction must not select a completed maneuver again.
        _advanceToManeuver(remaining);
      }
      final candidate = _intersections.elementAtOrNull(_next);
      intended = candidate?.intersection;
      final side = intended?.side;
      if (candidate == null) {
        _active = null;
        reason = 'no_upcoming_maneuver';
      } else {
        distance = remaining - candidate.remaining;
        eta = speed == null || speed == 0 ? null : distance / speed;
        if (side == null) {
          _active = null;
          reason = 'maneuver_has_no_signal';
        } else if (_active?.decision == _next) {
          reason = 'latched';
        } else {
          _active = null;
          for (var i = _next - 1; i >= 0; i--) {
            final prior = _intersections[i];
            if (prior.remaining > remaining) break;
            if (prior.remaining > candidate.remaining &&
                (side == SignalSide.left
                    ? prior.intersection.left
                    : prior.intersection.right)) {
              earlierTurns.add(remaining - prior.remaining);
            }
          }
          if (!reliableMatch) {
            reason = 'match_unreliable';
          } else if (earlierTurns.isNotEmpty) {
            reason = 'intermediate_same_side_turn';
          } else if (distance < 50 || (eta != null && eta < 8)) {
            _active = (decision: _next, side: side);
            reason = distance < 50 ? 'distance_threshold' : 'time_threshold';
          } else {
            reason = 'outside_activation_window';
          }
        }
      }
    }
    trace?.call({
      'maneuver': intended?.maneuver,
      'direction': intended?.side?.name,
      'routePosition': intended?.position,
      'remainingMeters': distance,
      'reliableSpeedMps': speed,
      'estimatedSeconds': eta,
      'intermediateSameSideTurnsMeters': earlierTurns,
      'activationReason': reason,
      'active': _active != null,
    });
  }
}
