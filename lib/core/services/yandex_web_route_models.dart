import 'package:yandex_mapkit/yandex_mapkit.dart';
import '../utils/maneuver_signal.dart';
import '../utils/nav_math.dart';
import '../utils/navigation_lanes.dart';
import '../network/api_exception.dart';

class YandexRoute {
  static YandexRoute fromDrivingResult(DrivingSessionResult result) {
    _checkDrivingResult(result);
    final converted = YandexRoute.fromMapKit(result.routes!.first);
    if (!converted.hasValidGeometry) {
      throw const FormatException('Invalid driving geometry');
    }
    return converted;
  }

  static List<YandexRoute> alternativesFromDrivingResult(
    DrivingSessionResult result,
  ) {
    _checkDrivingResult(result);
    final routes = result.routes!
        .map(YandexRoute.fromMapKit)
        .where((route) => route.hasValidGeometry)
        .toList(growable: false);
    if (routes.isEmpty) throw const FormatException('Invalid driving geometry');
    return routes;
  }

  static void _checkDrivingResult(DrivingSessionResult result) {
    if (result.error == 'Network error') {
      throw const AppFailure(AppFailureKind.network);
    }
    if (result.error == 'Remote server error') {
      throw const AppFailure(AppFailureKind.serviceUnavailable);
    }
    if (result.error != null) throw const AppFailure(AppFailureKind.routeLoad);
    if (result.routes?.isNotEmpty != true) {
      throw const AppFailure(AppFailureKind.routeNoRoad);
    }
  }

  bool get hasValidGeometry =>
      points.length >= 2 &&
      points.any((point) => point != points.first) &&
      points.every(
        (point) =>
            point.latitude.isFinite &&
            point.longitude.isFinite &&
            point.latitude.abs() <= 90 &&
            point.longitude.abs() <= 180,
      );

  const YandexRoute({
    required this.points,
    required this.durationSeconds,
    required this.distanceMeters,
    this.traffic = const [],
    this.firstUTurnIndex,
    this.firstUTurnRight,
    this.originalPoints,
    this.outgoingStreetNames = const {},
    this.routeLaneSigns = const [],
    this.requestedOrigin,
    this.maneuverPositions = const [],
    this.signalTopology = const [],
    this.hasTolls = false,
    this.hasFerries = false,
    this.hasUnpavedRoads = false,
  });

  final List<Point> points;
  final double durationSeconds;
  final double distanceMeters;
  final List<RouteTraffic> traffic;
  final bool hasTolls;
  final bool hasFerries;
  final bool hasUnpavedRoads;

  /// Input to a Web router whose snapped departure agrees with the geometry.
  final Point? requestedOrigin;
  final List<double> maneuverPositions;
  final List<SignalIntersection> signalTopology;

  /// Route start or interior vertex of the first maneuver when it is a U-turn.
  final int? firstUTurnIndex;

  /// Whether the U-turn goes right, when the route source supplies the side.
  final bool? firstUTurnRight;

  /// Original geometry, when [points] includes an inserted U-turn vertex.
  final List<Point>? originalPoints;
  final Map<double, String> outgoingStreetNames;
  final List<RouteLaneSign> routeLaneSigns;

  factory YandexRoute.fromMapKit(DrivingRoute route) {
    var points = route.geometry;
    final traffic = [
      for (final type in route.jamTypes) RouteTraffic.fromYandexJamType(type),
    ];
    final edge = route.firstUTurnIndex;
    final offset = route.firstUTurnSegmentOffset;
    int? firstUTurnIndex;
    List<Point>? originalPoints;
    if (edge != null && edge >= 0 && edge < points.length - 1) {
      if (offset == 0) {
        firstUTurnIndex = edge;
      } else if (offset == 1 && edge < points.length - 2) {
        firstUTurnIndex = edge + 1;
      } else if (offset > 0 && offset < 1) {
        final start = points[edge];
        final end = points[edge + 1];
        firstUTurnIndex = edge + 1;
        originalPoints = List.unmodifiable(points);
        points = [...points];
        points.insert(
          firstUTurnIndex,
          Point(
            latitude: start.latitude + (end.latitude - start.latitude) * offset,
            longitude:
                start.longitude + (end.longitude - start.longitude) * offset,
          ),
        );
        if (edge < traffic.length) {
          traffic.insert(firstUTurnIndex, traffic[edge]);
        }
      }
    }
    final laneSigns = parseLaneSigns(route.routeLaneSigns);
    return YandexRoute(
      points: points,
      durationSeconds:
          route.metadata.weight.timeWithTraffic.value ??
          route.metadata.weight.time.value ??
          0,
      distanceMeters: route.metadata.weight.distance.value ?? 0,
      firstUTurnIndex: firstUTurnIndex,
      firstUTurnRight: firstUTurnIndex == null ? null : route.firstUTurnRight,
      originalPoints: originalPoints,
      routeLaneSigns: originalPoints == null
          ? laneSigns
          : List.unmodifiable([
              for (final sign in laneSigns)
                (
                  position: _remapRoutePosition(sign.position, edge!, offset),
                  maneuverPosition: _remapRoutePosition(
                    sign.maneuverPosition,
                    edge,
                    offset,
                  ),
                  lanes: sign.lanes,
                ),
            ]),
      traffic: traffic,
      hasTolls: route.hasTolls,
      hasFerries: route.hasFerries,
      hasUnpavedRoads: route.hasUnpavedRoads,
      maneuverPositions: originalPoints == null
          ? route.maneuverPositions
          : [
              for (final position in route.maneuverPositions)
                _remapRoutePosition(position, edge!, offset),
            ],
      outgoingStreetNames: originalPoints == null
          ? route.outgoingStreetNames
          : Map.unmodifiable({
              for (final name in route.outgoingStreetNames.entries)
                _remapRoutePosition(name.key, edge!, offset): name.value,
            }),
    );
  }
}

double _remapRoutePosition(double position, int edge, double offset) {
  if (position <= edge) return position;
  if (position >= edge + 1) return position + 1;
  final fraction = position - edge;
  return fraction < offset
      ? edge + fraction / offset
      : edge + 1 + (fraction - offset) / (1 - offset);
}
