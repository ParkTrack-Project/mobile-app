import 'dart:math' as math;

import 'package:yandex_mapkit/yandex_mapkit.dart';

import '../../../core/services/yandex_web_route.dart';
import '../../../core/utils/nav_math.dart';

class RouteOption {
  RouteOption(this.route, {this.recommended = false, this.guided = false})
    : prepared = PreparedRoute(
        route.points,
        traffic: route.traffic,
        maneuverPositions: route.maneuverPositions,
        firstUTurnIndex: route.firstUTurnIndex,
        firstUTurnRight: route.firstUTurnRight,
      );

  final YandexRoute route;
  final PreparedRoute prepared;
  final bool recommended;
  final bool guided;

  bool equivalentTo(RouteOption other) {
    final length = prepared.totalDistance;
    final otherLength = other.prepared.totalDistance;
    if ((length - otherLength).abs() > math.max(24, length * .015)) {
      return false;
    }
    return _sharesGeometry(prepared, other.prepared) &&
        _sharesGeometry(other.prepared, prepared);
  }

  static bool _sharesGeometry(PreparedRoute a, PreparedRoute b) {
    // Sample by distance so differing provider vertex density is irrelevant.
    final spacing = math.max(20.0, a.totalDistance / 70);
    var carried = 0.0;
    for (var index = 1; index < a.points.length; index++) {
      final from = a.points[index - 1];
      final to = a.points[index];
      final edge = navDistanceM(from, to);
      if (edge <= 0) continue;
      var offset = spacing - carried;
      while (offset <= edge) {
        final fraction = offset / edge;
        final sample = Point(
          latitude: from.latitude + (to.latitude - from.latitude) * fraction,
          longitude:
              from.longitude + (to.longitude - from.longitude) * fraction,
        );
        if (b
                .match(
                  sample,
                  hintSegment: (index * b.points.length / a.points.length)
                      .floor(),
                )
                .distanceFromRoute >
            12) {
          return false;
        }
        offset += spacing;
      }
      carried = edge + spacing - offset;
    }
    return navDistanceM(a.points.first, b.points.first) <= 16 &&
        navDistanceM(a.points.last, b.points.last) <= 16;
  }

  /// Only join a route near its departure with a compatible course.
  bool canJoin(Point position, {required double accuracy, double? course}) {
    final match = prepared.matchAnywhere(position);
    if (match.distanceFromRoute > (accuracy + 10).clamp(20, 45)) return false;
    if (prepared.totalDistance - prepared.remainingDistance(match) > 500) {
      return false;
    }
    if (course == null) return true;
    final delta = (prepared.bearingAt(match) - course + 540) % 360 - 180;
    return delta.abs() < 70;
  }
}

List<RouteOption> routeOptions(Iterable<YandexRoute> routes) {
  final options = <RouteOption>[];
  for (final route in routes) {
    if (!route.hasValidGeometry) continue;
    final option = RouteOption(route, recommended: options.isEmpty);
    if (options.any(option.equivalentTo)) continue;
    options.add(option);
  }
  if (options.length < 2) return List.unmodifiable(options);
  final alternatives = options.skip(1).indexed.toList()
    ..sort((a, b) {
      final time = _compareDuration(a.$2, b.$2);
      return time != 0 ? time : a.$1.compareTo(b.$1);
    });
  return List.unmodifiable([
    options.first,
    ...alternatives.take(2).map((entry) => entry.$2),
  ]);
}

int _compareDuration(RouteOption a, RouteOption b) {
  final secondsA = a.route.durationSeconds;
  final secondsB = b.route.durationSeconds;
  return (secondsA > 0 ? secondsA : double.infinity).compareTo(
    secondsB > 0 ? secondsB : double.infinity,
  );
}

RouteOption? hitTestRouteOptions(
  Point point,
  Iterable<RouteOption> options,
  RouteOption? selected,
  double tolerance,
) {
  final selectedDistance = selected?.prepared
      .matchAnywhere(point)
      .distanceFromRoute;
  // Ignore shared geometry and favor the visibly selected route.
  if (selectedDistance != null && selectedDistance <= tolerance * .45) {
    return null;
  }
  RouteOption? closest;
  var distance = math.min(tolerance, selectedDistance ?? tolerance);
  for (final option in options) {
    if (identical(option, selected)) continue;
    final candidate = option.prepared.matchAnywhere(point).distanceFromRoute;
    if (candidate >= distance) continue;
    closest = option;
    distance = candidate;
  }
  return closest;
}
