import 'nav_math.dart';

enum LaneUse { other, permitted, recommended }

enum LaneDirection {
  straight,
  left,
  slightLeft,
  sharpLeft,
  right,
  slightRight,
  sharpRight,
  uTurnLeft,
  uTurnRight,
  uTurn,
}

typedef NavigationLane = ({List<LaneDirection> directions, LaneUse use});
typedef RouteLaneSign = ({
  double position,
  double maneuverPosition,
  List<NavigationLane> lanes,
});

const _directions = {
  'STRAIGHT_AHEAD': LaneDirection.straight,
  'straight': LaneDirection.straight,
  'LEFT45': LaneDirection.slightLeft,
  'LEFT_SHIFT': LaneDirection.slightLeft,
  'slight left': LaneDirection.slightLeft,
  'merge to left': LaneDirection.slightLeft,
  'LEFT90': LaneDirection.left,
  'LEFT_FROM_RIGHT': LaneDirection.left,
  'left': LaneDirection.left,
  'LEFT135': LaneDirection.sharpLeft,
  'sharp left': LaneDirection.sharpLeft,
  'RIGHT45': LaneDirection.slightRight,
  'RIGHT_SHIFT': LaneDirection.slightRight,
  'slight right': LaneDirection.slightRight,
  'merge to right': LaneDirection.slightRight,
  'RIGHT90': LaneDirection.right,
  'RIGHT_FROM_LEFT': LaneDirection.right,
  'right': LaneDirection.right,
  'RIGHT135': LaneDirection.sharpRight,
  'sharp right': LaneDirection.sharpRight,
  'LEFT180': LaneDirection.uTurnLeft,
  'RIGHT180': LaneDirection.uTurnRight,
  'uturn': LaneDirection.uTurn,
  'reverse': LaneDirection.uTurn,
};

List<RouteLaneSign> parseLaneSigns(List<dynamic> source) {
  final signs = <RouteLaneSign>[];
  for (final sign in source) {
    if (sign case [
      final num position,
      final num maneuver,
      final List rawLanes,
    ]) {
      final lanes = <NavigationLane>[];
      for (final lane in rawLanes) {
        if (lane case [
          final List directions,
          final bool permitted,
          final bool recommended,
        ]) {
          final parsed = directions
              .map((direction) => _directions[direction])
              .toList();
          if (parsed.isEmpty || parsed.any((direction) => direction == null)) {
            break;
          }
          lanes.add((
            directions: List.unmodifiable(parsed.cast<LaneDirection>().toSet()),
            use: recommended
                ? LaneUse.recommended
                : permitted
                ? LaneUse.permitted
                : LaneUse.other,
          ));
        } else {
          break;
        }
      }
      if (lanes.length == rawLanes.length &&
          lanes.any((lane) => lane.use != LaneUse.other) &&
          position.isFinite &&
          maneuver.isFinite &&
          position >= 0 &&
          position <= maneuver) {
        signs.add((
          position: position.toDouble(),
          maneuverPosition: maneuver.toDouble(),
          lanes: List.unmodifiable(lanes),
        ));
      }
    }
  }
  return List.unmodifiable(signs);
}

class RouteLaneIndex {
  RouteLaneIndex(PreparedRoute route, List<RouteLaneSign> signs) {
    for (final sign in signs) {
      final at = route.remainingAtRoutePosition(sign.position);
      final maneuver = route.remainingAtRoutePosition(sign.maneuverPosition);
      if (at == null || maneuver == null || at - maneuver > _approachMeters) {
        continue;
      }
      _entries.add((at: at, maneuver: maneuver, lanes: sign.lanes));
    }
    _entries.sort((a, b) => a.maneuver.compareTo(b.maneuver));
  }

  static const _approachMeters = 300;
  static const _matchingMeters = 12;
  final _entries =
      <({double at, double maneuver, List<NavigationLane> lanes})>[];

  List<NavigationLane> forTurn(double remaining, double distanceToTurn) {
    if (distanceToTurn <= 0 || distanceToTurn > _approachMeters) {
      return const [];
    }
    final target = remaining - distanceToTurn;
    var low = 0;
    var high = _entries.length;
    while (low < high) {
      final middle = (low + high) ~/ 2;
      if (_entries[middle].maneuver < target - _matchingMeters) {
        low = middle + 1;
      } else {
        high = middle;
      }
    }
    var nearest = double.infinity;
    List<NavigationLane> lanes = const [];
    for (var i = low; i < _entries.length; i++) {
      final sign = _entries[i];
      if (sign.maneuver > target + _matchingMeters) break;
      if (sign.maneuver >= remaining) continue;
      final offset = target - sign.maneuver;
      final difference = (remaining - sign.at).abs();
      // Prefer the annotation closest to the card's maneuver, then its nearest sign.
      final score = offset.abs() * (_approachMeters * 2) + difference;
      if (score < nearest) {
        nearest = score;
        lanes = sign.lanes;
      }
    }
    return lanes;
  }
}
