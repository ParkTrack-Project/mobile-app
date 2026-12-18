import 'dart:math' hide Point;
import 'dart:ui' show Offset;
import 'package:yandex_mapkit/yandex_mapkit.dart';
import '../localization/app_localizations.dart';
import 'maneuver_silhouette.dart';

const _kEarthRadius = 6371000.0;

abstract final class NavigationRoutePolicy {
  static const snapDistanceMeters = 10.0;
  static const snapHysteresisMeters = 20.0;
  static const rerouteDistanceMeters = 30.0;
}

enum TurnDirection {
  left,
  slightLeft,
  straight,
  slightRight,
  right,
  uTurn,
  arrive,
}

class NavTurn {
  final TurnDirection direction;
  final double distanceMeters;
  final int? pointIndex;
  final bool uTurnRight;
  final String? streetName;
  final ManeuverArrow? Function(double zoom)? _arrowAtZoom;

  const NavTurn(
    this.direction,
    this.distanceMeters, {
    this.pointIndex,
    this.uTurnRight = false,
    this.streetName,
  }) : _arrowAtZoom = null;

  NavTurn._(
    this.direction,
    this.distanceMeters,
    this.pointIndex,
    this._arrowAtZoom,
    this.uTurnRight, {
    this.streetName,
  });

  ManeuverArrow? arrowAtZoom(double zoom) => _arrowAtZoom?.call(zoom);
}

class ManeuverArrow {
  const ManeuverArrow({required this.outline, required this.traffic});

  final List<Point> outline;
  final RouteTraffic traffic;
}

abstract final class NavigationMapStyle {
  static const routeWidth = 14.0;
  static const routeOutlineWidth = 1.0;
  static const gradientLength = 5.0;
  static const turnRadius = 12.0;
  static const arrowShaftWidth = routeWidth;
  static const arrowHeadWidth = routeWidth * 1.8;
  static const arrowHeadLength = routeWidth * 1.1;
  static const arrowOutlineWidth = routeWidth * 0.1;
  static const arrowFill = 0xffffffff;
  static const arrowTurnRadius = routeWidth * 0.32;
  static const minimumArrowLength = routeWidth * 3.5;
  static const preferredArrowLength = routeWidth * 4.4;
  static const maximumArrowLength = routeWidth * 5;
  static const maneuverShowSpanMeters = 2100.0;
  static const maneuverHideSpanMeters = 2300.0;

  static double metersPerLogicalPixel(double latitude, double zoom) =>
      2 * pi * _kEarthRadius * cos(latitude * pi / 180) / (256 * pow(2, zoom));

  static bool showManeuvers(double groundSpan, {required bool wasVisible}) =>
      groundSpan.isFinite &&
      groundSpan <=
          (wasVisible ? maneuverHideSpanMeters : maneuverShowSpanMeters);
}

enum RouteTraffic {
  unknown(0xff1975ff, 0xff0e408c),
  free(0xff82ea0f, 0xff488108),
  slow(0xffffff41, 0xff8c8c24),
  heavy(0xfffc5414, 0xff8b2e0b),
  jam(0xff902104, 0xff4f1202),
  standstill(0xff902104, 0xff4f1202);

  const RouteTraffic(this.argb, this._outline);
  final int argb;
  final int _outline;

  static RouteTraffic fromYandexJamType(String type) => switch (type) {
    'FREE' => free,
    'LIGHT' => slow,
    'HARD' => heavy,
    'VERY_HARD' => jam,
    'BLOCKED' => standstill,
    _ => unknown,
  };

  int colorFor({required bool dark}) => switch (this) {
    unknown when dark => 0xff648ff3,
    _ => argb,
  };

  int outlineFor({required bool dark}) => switch (this) {
    unknown when dark => 0xff374f86,
    _ => _outline,
  };
}

typedef RouteTrafficRun = ({double endRemainingMeters, RouteTraffic traffic});

typedef CursorForecast = ({List<Point> path, Duration duration});
typedef RouteManeuverArrow = ({int id, bool primary, ManeuverArrow arrow});

class NavigationRouteLine {
  const NavigationRouteLine(this.startSegment, this.points, this.traffic);

  final int startSegment;
  final List<Point> points;
  final RouteTraffic traffic;
}

({List<Point> points, List<RouteTraffic> traffic}) joinRouteLines(
  List<NavigationRouteLine> lines,
) {
  final points = <Point>[];
  final traffic = <RouteTraffic>[];
  for (final line in lines) {
    for (final point in line.points) {
      if (points.isNotEmpty && points.last == point) continue;
      if (points.isNotEmpty) traffic.add(line.traffic);
      points.add(point);
    }
  }
  return (points: points, traffic: traffic);
}

class RouteMatch {
  const RouteMatch({
    required this.segment,
    required this.t,
    required this.projectedPoint,
    required this.distanceFromRoute,
  });

  final int segment;
  final double t;
  final Point projectedPoint;
  final double distanceFromRoute;
}

class _PreparedTurn {
  const _PreparedTurn(
    this.pointIndex,
    this.direction, {
    this.uTurnRight = false,
  });

  final int pointIndex;
  final TurnDirection direction;
  final bool uTurnRight;
}

/// Immutable route index used by the navigation hot path.
///
/// Segment lengths, remaining distances and turns are calculated once when a
/// route is received. Position updates then inspect only a small window around
/// the last matched segment instead of repeatedly walking the whole polyline.
class PreparedRoute {
  PreparedRoute(
    List<Point> points, {
    List<RouteTraffic> traffic = const [],
    int? firstUTurnIndex,
    bool? firstUTurnRight,
    Map<double, String> outgoingStreetNames = const {},
    List<double>? maneuverPositions,
  }) : points = List.unmodifiable(points),
       _segmentLengths = _buildSegmentLengths(points),
       _turns = _buildTurns(points, firstUTurnIndex, firstUTurnRight),
       _traffic = traffic.length == points.length - 1
           ? List.unmodifiable(traffic)
           : const [],
       _trafficRunStarts = _buildTrafficRunStarts(traffic),
       _outgoingStreetNames = Map.unmodifiable(outgoingStreetNames),
       _annotatedManeuverPositions = maneuverPositions == null
           ? null
           : List.unmodifiable(maneuverPositions);

  final List<Point> points;
  final List<double> _segmentLengths;
  late final List<double> _remainingAtPoint = _buildRemainingDistances(
    _segmentLengths,
    points.length,
  );
  final List<_PreparedTurn> _turns;
  final List<RouteTraffic> _traffic;
  final List<int> _trafficRunStarts;
  final Map<double, String> _outgoingStreetNames;
  final List<double>? _annotatedManeuverPositions;
  late final Map<int, String> _streetNamesByTurn = _matchStreetNames();
  final _maneuverGeometry = <int, _LocatedManeuver?>{};
  double? _maneuverGeometryZoom;
  late final List<double> _arrowPositions =
      (_annotatedManeuverPositions ??
              [for (final turn in _turns) turn.pointIndex.toDouble()])
          .where(
            (position) =>
                position.isFinite &&
                position > 0 &&
                position < points.length - 1,
          )
          .toSet()
          .toList()
        ..sort();

  late final List<RouteTrafficRun> trafficOverview = _buildTrafficOverview();

  Map<int, String> _matchStreetNames() {
    if (_outgoingStreetNames.isEmpty) return const {};
    final annotations = <({double remaining, String name})>[];
    for (final MapEntry(key: position, value: rawName)
        in _outgoingStreetNames.entries) {
      final name = rawName.trim();
      if (name.isEmpty ||
          !position.isFinite ||
          position < 0 ||
          position >= points.length - 1) {
        continue;
      }
      final edge = position.floor();
      final remaining =
          _remainingAtPoint[edge] - _segmentLengths[edge] * (position - edge);
      annotations.add((remaining: remaining, name: name));
    }
    annotations.sort((a, b) => b.remaining.compareTo(a.remaining));
    final result = <int, String>{};
    var first = 0;
    const tolerance = 6.0;
    for (final turn in _turns) {
      final remaining = _remainingAtPoint[turn.pointIndex];
      while (first < annotations.length &&
          annotations[first].remaining > remaining + tolerance) {
        first++;
      }
      String? name;
      for (var i = first; i < annotations.length; i++) {
        final annotation = annotations[i];
        if (annotation.remaining < remaining - tolerance) break;
        if (name != null && name != annotation.name) {
          name = null;
          break;
        }
        name = annotation.name;
      }
      if (name != null) result[turn.pointIndex] = name;
    }
    return result;
  }

  bool get isValid => points.length >= 2;
  double get totalDistance =>
      _remainingAtPoint.isEmpty ? 0 : _remainingAtPoint.first;

  List<RouteTrafficRun> _buildTrafficOverview() {
    if (!isValid) return const [];
    if (_traffic.isEmpty) {
      return const [(endRemainingMeters: 0.0, traffic: RouteTraffic.unknown)];
    }
    return List.unmodifiable([
      for (var edge = 0; edge < _traffic.length; edge++)
        if (edge == _traffic.length - 1 || _traffic[edge] != _traffic[edge + 1])
          (
            endRemainingMeters: _remainingAtPoint[edge + 1],
            traffic: _traffic[edge],
          ),
    ]);
  }

  RouteMatch match(Point point, {int hintSegment = 0}) {
    if (!isValid) {
      return RouteMatch(
        segment: 0,
        t: 0,
        projectedPoint: point,
        distanceFromRoute: 0,
      );
    }

    final lastSegment = points.length - 2;
    final start = max(0, hintSegment - 5);
    final end = min(lastSegment, hintSegment + 40);
    var best = _matchRange(point, start, end);

    // A large jump, GPS recovery or app resume may put the user outside the
    // local search window. The expensive full scan is reserved for that case.
    if (best.distanceFromRoute > 30 && (start > 0 || end < lastSegment)) {
      best = _matchRange(point, 0, lastSegment);
    }
    return best;
  }

  /// Full search for infrequent interactions where there is no position hint.
  RouteMatch matchAnywhere(Point point) =>
      isValid ? nearestMatch(point) : match(point);

  double progressAt(RouteMatch match) =>
      totalDistance - remainingDistance(match);

  RouteMatch matchAtProgress(double meters, {required int hintSegment}) {
    final remaining = totalDistance - meters.clamp(0.0, totalDistance);
    final segment = _segmentAtRemainingDistance(remaining, hintSegment);
    final length = _segmentLengths[segment];
    return RouteMatch(
      segment: segment,
      t: length == 0
          ? 0
          : ((_remainingAtPoint[segment] - remaining) / length).clamp(0.0, 1.0),
      projectedPoint: _pointAtRemainingDistance(remaining, segment),
      distanceFromRoute: 0,
    );
  }

  /// Projects onto the part of the polyline the driver can actually reach.
  RouteMatch matchReachable(
    Point point, {
    required RouteMatch previous,
    required double reach,
    required double uncertainty,
    required double? heading,
  }) {
    final progress = progressAt(previous);
    final first = matchAtProgress(
      progress - reach,
      hintSegment: previous.segment,
    );
    final last = matchAtProgress(
      progress + reach,
      hintSegment: previous.segment,
    );
    return _matchRange(
      point,
      first.segment,
      last.segment,
      minimum: first.t,
      maximum: last.t,
      score: (candidate) {
        final distance = (progressAt(candidate) - progress).abs();
        // Either direction along an edge is possible, including when a
        // driver backs up or turns around.
        final angle = heading == null
            ? 0.0
            : _bearingDiff(bearingAt(candidate), heading).abs();
        // A reliable heading must distinguish a return segment from the same
        // road traversed in the opposite direction. Treating 178 degrees as
        // a 2 degree match keeps completed U-turns on the incoming edge.
        final alignment = angle / 90;
        return candidate.distanceFromRoute +
            distance * 0.12 +
            alignment * min(4.0, uncertainty / 2);
      },
    );
  }

  /// Matches a bounded forward window while respecting travel heading. This
  /// is used around explicit U-turns where incoming and outgoing geometry can
  /// overlap but be far apart in cumulative route distance.
  RouteMatch matchProgressWindow(
    Point point, {
    required double startMeters,
    required double endMeters,
    required int hintSegment,
    required double heading,
  }) {
    final first = matchAtProgress(startMeters, hintSegment: hintSegment);
    final last = matchAtProgress(endMeters, hintSegment: first.segment);
    return _matchRange(
      point,
      first.segment,
      last.segment,
      minimum: first.t,
      maximum: last.t,
      score: (candidate) {
        final angle = (_bearingDiff(bearingAt(candidate), heading)).abs();
        return candidate.distanceFromRoute + angle * .12;
      },
    );
  }

  RouteMatch nearestMatch(Point point) =>
      _matchRange(point, 0, points.length - 2);

  double remainingDistance(RouteMatch match) {
    if (!isValid || match.segment >= _segmentLengths.length) return 0;
    final segmentRemainder =
        _segmentLengths[match.segment] * (1 - match.t.clamp(0.0, 1.0));
    return segmentRemainder + _remainingAtPoint[match.segment + 1];
  }

  double? remainingAtRoutePosition(double position) {
    if (!position.isFinite || position < 0 || position >= points.length - 1) {
      return null;
    }
    final edge = position.floor();
    return _remainingAtPoint[edge] - _segmentLengths[edge] * (position - edge);
  }

  List<RouteTraffic> trafficAlong(List<Point> route) {
    if (_traffic.isEmpty || route.length < 2) return const [];
    final result = <RouteTraffic>[];
    var start = match(route.first);
    for (var i = 1; i < route.length; i++) {
      final a = route[i - 1];
      final b = route[i];
      final middle = match(
        Point(
          latitude: (a.latitude + b.latitude) / 2,
          longitude: (a.longitude + b.longitude) / 2,
        ),
        hintSegment: start.segment,
      );
      final end = match(b, hintSegment: middle.segment);
      final bearing = navBearingDeg(a, b);
      final sameRoad =
          start.distanceFromRoute <= 8 &&
          middle.distanceFromRoute <= 8 &&
          end.distanceFromRoute <= 8 &&
          remainingDistance(start) > remainingDistance(end) &&
          _bearingDiff(
                bearing,
                navBearingDeg(
                  points[middle.segment],
                  points[middle.segment + 1],
                ),
              ).abs() <
              25;
      final traffic = _traffic[middle.segment];
      final endSegment = end.t == 0 ? end.segment - 1 : end.segment;
      final sameTraffic =
          sameRoad &&
          _traffic
              .getRange(start.segment, max(start.segment, endSegment) + 1)
              .every((level) => level == traffic);
      result.add(sameTraffic ? traffic : RouteTraffic.unknown);
      start = end;
    }
    return result;
  }

  List<double> maneuversAlong(List<double> positions, List<Point> geometry) {
    if (positions.isEmpty || !isValid || geometry.length < 2) return const [];
    final other = PreparedRoute(geometry);
    final result = <double>[];
    var segment = 0;
    for (final position in positions) {
      if (!position.isFinite ||
          position <= 0 ||
          position >= points.length - 1) {
        continue;
      }
      final edge = position.floor();
      final distance = _distanceAt(position);
      if (distance < 12 || totalDistance - distance < 12) continue;
      final before = other.match(
        _pointAtRemainingDistance(distance + 12, edge),
        hintSegment: segment,
      );
      final turn = other.match(
        _pointAtRemainingDistance(distance, edge),
        hintSegment: before.segment,
      );
      final after = other.match(
        _pointAtRemainingDistance(distance - 12, edge),
        hintSegment: turn.segment,
      );
      final beforeDistance = other.remainingDistance(before);
      final turnDistance = other.remainingDistance(turn);
      final afterDistance = other.remainingDistance(after);
      if (before.distanceFromRoute > 5 ||
          turn.distanceFromRoute > 5 ||
          after.distanceFromRoute > 5 ||
          beforeDistance - turnDistance < 7 ||
          turnDistance - afterDistance < 7) {
        continue;
      }
      segment = turn.segment;
      result.add(turn.segment + turn.t);
    }
    return result;
  }

  NavTurn? nextTurn(RouteMatch match) {
    final turnIndex = _nextTurnIndex(match);
    if (turnIndex == _turns.length) return null;
    final turn = _turns[turnIndex];
    final remaining = remainingDistance(match);
    final distance = remaining - _remainingAtPoint[turn.pointIndex];
    if (distance > 3000) return null;
    return NavTurn._(
      turn.direction,
      max(0, distance),
      turn.pointIndex,
      (zoom) => _maneuverArrow(
        position: turn.pointIndex.toDouble(),
        previous: turnIndex == 0
            ? 0
            : _turns[turnIndex - 1].pointIndex.toDouble(),
        next: turnIndex + 1 == _turns.length
            ? points.length - 1.0
            : _turns[turnIndex + 1].pointIndex.toDouble(),
        zoom: zoom,
      )?.toArrow(),
      turn.uTurnRight,
      streetName: _streetNamesByTurn[turn.pointIndex],
    );
  }

  int _nextTurnIndex(RouteMatch match) {
    if (_turns.isNotEmpty &&
        _turns.first.pointIndex == 0 &&
        totalDistance - remainingDistance(match) < 12) {
      return 0;
    }
    var start = 0;
    var end = _turns.length;
    while (start < end) {
      final middle = (start + end) ~/ 2;
      if (_turns[middle].pointIndex <= match.segment) {
        start = middle + 1;
      } else {
        end = middle;
      }
    }
    return start;
  }

  double? distanceBetweenUpcomingTurns(RouteMatch match) {
    final first = _nextTurnIndex(match);
    if (first + 1 >= _turns.length) return null;
    return _remainingAtPoint[_turns[first].pointIndex] -
        _remainingAtPoint[_turns[first + 1].pointIndex];
  }

  List<RouteManeuverArrow> maneuverArrows(
    RouteMatch match,
    double zoom, {
    Point? near,
    double radiusMeters = double.infinity,
  }) => maneuverCandidates(
    match,
    zoom,
    near: near,
    radiusMeters: radiusMeters,
  ).whereType<RouteManeuverArrow>().toList(growable: false);

  /// Yields rejected candidates as well, so callers can bound work per frame.
  Iterable<RouteManeuverArrow?> maneuverCandidates(
    RouteMatch match,
    double zoom, {
    Point? near,
    double radiusMeters = double.infinity,
  }) sync* {
    if (_maneuverGeometryZoom != zoom) {
      _maneuverGeometryZoom = zoom;
      _maneuverGeometry.clear();
    }
    final visible = <_LocatedManeuver>[];
    final first = firstUpcomingManeuverIndex(match);
    for (var i = first; i < _arrowPositions.length; i++) {
      final position = _arrowPositions[i];
      final center = _pointAtRemainingDistance(
        _distanceAt(position),
        position.floor(),
      );
      if (near != null && navDistanceM(near, center) > radiusMeters) {
        yield null;
        continue;
      }
      final arrow = _maneuverGeometry.putIfAbsent(
        i,
        () => _maneuverArrow(
          position: position,
          previous: i == 0 ? 0 : _arrowPositions[i - 1],
          next: i + 1 == _arrowPositions.length
              ? points.length - 1.0
              : _arrowPositions[i + 1],
          zoom: zoom,
        ),
      );
      if (arrow != null &&
          !visible.any(
            (earlier) => arrow.silhouette.overlaps(
              earlier.silhouette,
              arrow.project(earlier.tip),
            ),
          )) {
        visible.add(arrow);
        yield (
          id: position == position.floor() ? position.toInt() : -i - 1,
          primary: visible.length == 1,
          arrow: arrow.toArrow(),
        );
      } else {
        yield null;
      }
    }
  }

  int firstUpcomingManeuverIndex(RouteMatch match) {
    final progress = match.segment + match.t;
    var low = 0;
    var high = _arrowPositions.length;
    while (low < high) {
      final middle = (low + high) ~/ 2;
      if (_arrowPositions[middle] <= progress) {
        low = middle + 1;
      } else {
        high = middle;
      }
    }
    return low;
  }

  CursorForecast? cursorForecast(
    RouteMatch match, {
    required double speedMps,
    required double heading,
  }) {
    if (!isValid ||
        speedMps < 0.7 ||
        !speedMps.isFinite ||
        !heading.isFinite ||
        match.distanceFromRoute > 15) {
      return null;
    }
    final segment = match.segment;
    final bearing = navBearingDeg(points[segment], points[segment + 1]);
    if (_bearingDiff(heading, bearing).abs() > 45) return null;

    final remaining = remainingDistance(match);
    final first = _nextTurnIndex(match);
    final limit = first == _turns.length
        ? 0.0
        : _remainingAtPoint[_turns[first].pointIndex];
    final distance = min(min(25.0, speedMps * 1.6), remaining - limit);
    if (distance < 0.5) return null;
    final end = remaining - distance;
    final path = <Point>[match.projectedPoint];
    for (var i = segment + 1; _remainingAtPoint[i] > end; i++) {
      path.add(points[i]);
    }
    path.add(_pointAtRemainingDistance(end, segment));
    return (
      path: path,
      duration: Duration(milliseconds: (distance / speedMps * 1000).round()),
    );
  }

  late final List<NavigationRouteLine> fullLines = isValid
      ? remainingLines(
          RouteMatch(
            segment: 0,
            t: 0,
            projectedPoint: points.first,
            distanceFromRoute: 0,
          ),
        )
      : const [];

  (int, double, double)? _lastLineStart;
  List<NavigationRouteLine> _lastLines = const [];

  List<NavigationRouteLine> remainingLines(RouteMatch match) {
    if (!isValid) return const [];
    final startKey = (
      match.segment,
      match.projectedPoint.latitude,
      match.projectedPoint.longitude,
    );
    if (startKey == _lastLineStart) return _lastLines;
    final lines = <NavigationRouteLine>[];
    var start = match.segment;
    var point = match.projectedPoint;
    while (start < points.length - 1) {
      final traffic = _traffic.isEmpty ? RouteTraffic.unknown : _traffic[start];
      var end = points.length - 1;
      if (_traffic.isNotEmpty) {
        end = start + 1;
        while (end < _traffic.length && _traffic[end] == traffic) {
          end++;
        }
      }
      lines.add(
        NavigationRouteLine(_traffic.isEmpty ? 0 : _trafficRunStarts[start], [
          point,
          ...points.getRange(start + 1, end + 1),
        ], traffic),
      );
      start = end;
      point = points[start];
    }
    _lastLineStart = startKey;
    return _lastLines = List.unmodifiable(lines);
  }

  /// Short leading slice that can change without rebuilding the route tail.
  List<NavigationRouteLine> linesBetween(RouteMatch from, RouteMatch to) {
    if (from.segment + from.t >= to.segment + to.t) return const [];
    final lines = <NavigationRouteLine>[];
    var start = from.segment;
    var point = from.projectedPoint;
    while (start <= to.segment) {
      final traffic = _traffic.isEmpty ? RouteTraffic.unknown : _traffic[start];
      var end = start;
      while (end < to.segment &&
          (_traffic.isEmpty || _traffic[end + 1] == traffic)) {
        end++;
      }
      final endPoint = end == to.segment ? to.projectedPoint : points[end + 1];
      if (end > start || point != endPoint) {
        lines.add(
          NavigationRouteLine(start, [
            point,
            ...points.getRange(start + 1, end + 1),
            endPoint,
          ], traffic),
        );
      }
      start = end + 1;
      point = endPoint;
    }
    return lines;
  }

  double bearingAt(RouteMatch match) =>
      navBearingDeg(points[match.segment], points[match.segment + 1]);

  List<Point> pathBetweenMatches(RouteMatch from, RouteMatch to) {
    if (from.segment + from.t > to.segment + to.t) {
      return pathBetweenMatches(to, from).reversed.toList(growable: false);
    }
    return [
      from.projectedPoint,
      ...points.getRange(from.segment + 1, to.segment + 1),
      to.projectedPoint,
    ];
  }

  double _distanceAt(double position) {
    final edge = position.floor();
    return _remainingAtPoint[edge] -
        (edge < _segmentLengths.length
            ? _segmentLengths[edge] * (position - edge)
            : 0);
  }

  _LocatedManeuver? _maneuverArrow({
    required double position,
    required double previous,
    required double next,
    required double zoom,
  }) {
    if (position == 0) return null;
    final index = position.floor();
    final turn = _distanceAt(position);
    final metersPerPixel = NavigationMapStyle.metersPerLogicalPixel(
      points[index].latitude,
      zoom,
    );
    if (!metersPerPixel.isFinite || metersPerPixel <= 0) return null;

    const width = NavigationMapStyle.routeWidth;
    const head = NavigationMapStyle.arrowHeadLength;
    const radius = NavigationMapStyle.arrowTurnRadius;
    const tailRadius = NavigationMapStyle.arrowShaftWidth / 2;
    const minimumIncoming = width * 1.2 - tailRadius;
    const preferredLength = NavigationMapStyle.preferredArrowLength;
    const maximumLength = NavigationMapStyle.maximumArrowLength;
    final previousDistance = _distanceAt(previous);
    final nextDistance = _distanceAt(next);
    final center = _pointAtRemainingDistance(turn, index);
    final approach = _projectNear(
      center,
      _pointAtRemainingDistance(
        min(previousDistance, turn + width * metersPerPixel),
        index,
      ),
      metersPerPixel,
    );
    final exit = _projectNear(
      center,
      _pointAtRemainingDistance(
        max(nextDistance, turn - width * metersPerPixel),
        index,
      ),
      metersPerPixel,
    );
    final tangentProduct = approach.distance * exit.distance;
    if (tangentProduct < 0.01) return null;
    final tangentDot = approach.dx * exit.dx + approach.dy * exit.dy;
    // A retraced centerline cannot show two distinct shafts.
    final tangentCross = approach.dx * exit.dy - approach.dy * exit.dx;
    if (tangentDot > 0 && tangentCross.abs() < tangentProduct * 0.001) {
      return null;
    }
    // Zero on a straight road and one for a complete reversal.
    final bend = ((1 + tangentDot / tangentProduct) / 2).clamp(0.0, 1.0);
    final minimumStart = turn + minimumIncoming * metersPerPixel;
    if (previousDistance < minimumStart) return null;
    final preferredIncoming = width * (1.5 + bend * 0.1) - tailRadius;
    final preferredStart = min(
      previousDistance,
      turn + preferredIncoming * metersPerPixel,
    );
    final supportLength = head + width * 0.5 + radius;
    final preferredOutgoing = width * (2.25 + bend * 0.15);
    final firstTip = max(
      nextDistance,
      turn - preferredOutgoing * metersPerPixel,
    );
    if (turn - firstTip < supportLength * metersPerPixel) return null;
    final lastTip = max(
      nextDistance,
      minimumStart - (maximumLength - tailRadius) * metersPerPixel,
    );
    if (firstTip < lastTip) return null;
    final step = width * 0.125 * metersPerPixel;
    for (var end = firstTip; ; end = max(lastTip, end - step)) {
      final start = min(
        preferredStart,
        max(
          minimumStart,
          end + (preferredLength - tailRadius) * metersPerPixel,
        ),
      );
      final supportStart = end == firstTip
          ? turn
          : end + supportLength * metersPerPixel;
      final support = _arc(supportStart, end, index);
      final tip = support.last;
      final departure = _segmentAtRemainingDistance(end, index);
      final tangent =
          _projectNear(tip, points[departure + 1], metersPerPixel) -
          _projectNear(tip, points[departure], metersPerPixel);
      if (tangent.distance >= 0.01) {
        final direction = tangent / tangent.distance;
        // Check the whole head and its approach in projected pixels, including
        // every vertex in the interval so uneven digitization cannot hide a bend.
        if (_hasHeadSupport(
          support,
          tip,
          direction,
          metersPerPixel,
          supportLength,
        )) {
          final silhouette = ManeuverSilhouette.build(
            route: [
              for (final point in _arc(start, supportStart, index))
                _projectNear(tip, point, metersPerPixel),
            ],
            direction: direction,
            shaftWidth: NavigationMapStyle.arrowShaftWidth,
            headWidth: NavigationMapStyle.arrowHeadWidth,
            headLength: head,
            outlineWidth: NavigationMapStyle.arrowOutlineWidth,
            turnRadius: radius,
            minimumLength: NavigationMapStyle.minimumArrowLength,
            maximumLength: maximumLength,
          );
          if (silhouette != null) {
            return _LocatedManeuver(
              silhouette,
              tip,
              metersPerPixel,
              _traffic.isEmpty ? RouteTraffic.unknown : _traffic[index],
            );
          }
        }
      }
      if (end == lastTip) return null;
    }
  }

  List<Point> _arc(double start, double end, int hint) {
    final first = _segmentAtRemainingDistance(start, hint);
    return [
      _pointAtRemainingDistance(start, first),
      for (
        var i = first + 1;
        i < points.length && _remainingAtPoint[i] > end;
        i++
      )
        if (_remainingAtPoint[i] < start) points[i],
      _pointAtRemainingDistance(end, first),
    ];
  }

  int _segmentAtRemainingDistance(double distance, int hint) {
    var i = hint;
    while (i > 0 && _remainingAtPoint[i] < distance) {
      i--;
    }
    while (i < points.length - 2 && _remainingAtPoint[i + 1] > distance) {
      i++;
    }
    return i;
  }

  Point _pointAtRemainingDistance(double distance, int hint) {
    final i = _segmentAtRemainingDistance(distance, hint);
    final length = _segmentLengths[i];
    if (length <= 0) return points[i];
    final t = ((_remainingAtPoint[i] - distance) / length).clamp(0.0, 1.0);
    final a = points[i];
    final b = points[i + 1];
    return Point(
      latitude: a.latitude + (b.latitude - a.latitude) * t,
      longitude: a.longitude + (b.longitude - a.longitude) * t,
    );
  }

  RouteMatch _matchRange(
    Point point,
    int start,
    int end, {
    double minimum = 0,
    double maximum = 1,
    double Function(RouteMatch)? score,
  }) {
    var bestSegment = start;
    var bestT = 0.0;
    var bestDistance = double.infinity;
    var bestScore = double.infinity;
    var bestPoint = points[start];

    for (var i = start; i <= end; i++) {
      final a = points[i];
      final b = points[i + 1];
      final scale = cos((a.latitude + b.latitude) * pi / 360);
      final dx = (b.longitude - a.longitude) * scale;
      final dy = b.latitude - a.latitude;
      final lengthSquared = dx * dx + dy * dy;
      var t = 0.0;
      if (lengthSquared > 1e-18) {
        t =
            ((point.longitude - a.longitude) * scale * dx +
                (point.latitude - a.latitude) * dy) /
            lengthSquared;
      }
      t = t.clamp(i == start ? minimum : 0.0, i == end ? maximum : 1.0);
      final projected = Point(
        latitude: a.latitude + t * dy,
        longitude: a.longitude + t * (b.longitude - a.longitude),
      );
      final distance = navDistanceM(point, projected);
      final candidateScore = score == null
          ? distance
          : score(
              RouteMatch(
                segment: i,
                t: t,
                projectedPoint: projected,
                distanceFromRoute: distance,
              ),
            );
      if (candidateScore < bestScore) {
        bestScore = candidateScore;
        bestSegment = i;
        bestT = t;
        bestDistance = distance;
        bestPoint = projected;
      }
    }
    return RouteMatch(
      segment: bestSegment,
      t: bestT,
      projectedPoint: bestPoint,
      distanceFromRoute: bestDistance,
    );
  }

  static List<double> _buildSegmentLengths(List<Point> points) {
    return [
      for (var i = 0; i < points.length - 1; i++)
        navDistanceM(points[i], points[i + 1]),
    ];
  }

  static List<int> _buildTrafficRunStarts(List<RouteTraffic> traffic) {
    final starts = <int>[];
    var start = 0;
    for (var i = 0; i < traffic.length; i++) {
      if (i > 0 && traffic[i] != traffic[i - 1]) {
        start = i;
      }
      starts.add(start);
    }
    return starts;
  }

  static List<double> _buildRemainingDistances(
    List<double> lengths,
    int pointCount,
  ) {
    final result = List<double>.filled(pointCount, 0);
    for (var i = lengths.length - 1; i >= 0; i--) {
      result[i] = result[i + 1] + lengths[i];
    }
    return result;
  }

  static List<_PreparedTurn> _buildTurns(
    List<Point> points,
    int? firstUTurnIndex,
    bool? firstUTurnRight,
  ) {
    final result = <_PreparedTurn>[];
    final explicit =
        firstUTurnIndex != null &&
        firstUTurnIndex >= 0 &&
        firstUTurnIndex < points.length - 1;
    if (explicit) {
      result.add(
        _PreparedTurn(
          firstUTurnIndex,
          TurnDirection.uTurn,
          uTurnRight: firstUTurnRight ?? false,
        ),
      );
    }
    for (
      var i = explicit ? firstUTurnIndex + 1 : 1;
      i < points.length - 1;
      i++
    ) {
      final before = navBearingDeg(points[i - 1], points[i]);
      final after = navBearingDeg(points[i], points[i + 1]);
      final difference = _bearingDiff(after, before);
      if (difference.abs() >= 18) {
        result.add(
          _PreparedTurn(
            i,
            _classifyTurn(difference),
            uTurnRight: difference > 150,
          ),
        );
      }
    }
    return List.unmodifiable(result);
  }
}

class _LocatedManeuver {
  _LocatedManeuver(
    this.silhouette,
    this.tip,
    this.metersPerPixel,
    this.traffic,
  );

  final ManeuverSilhouette silhouette;
  final Point tip;
  final double metersPerPixel;
  final RouteTraffic traffic;

  Offset project(Point point) => _projectNear(tip, point, metersPerPixel);

  late final ManeuverArrow _arrow = _buildArrow();

  ManeuverArrow toArrow() => _arrow;

  ManeuverArrow _buildArrow() {
    final latitudePerPixel = metersPerPixel * 180 / (_kEarthRadius * pi);
    final longitudePerPixel = latitudePerPixel / cos(tip.latitude * pi / 180);
    return ManeuverArrow(
      outline: [
        for (final point in silhouette.exterior)
          Point(
            latitude: tip.latitude + point.dy * latitudePerPixel,
            longitude:
                (tip.longitude + point.dx * longitudePerPixel + 540) % 360 -
                180,
          ),
      ],
      traffic: traffic,
    );
  }
}

Offset _projectNear(Point origin, Point point, double metersPerPixel) {
  final latitudePerPixel = metersPerPixel * 180 / (_kEarthRadius * pi);
  final longitudePerPixel = latitudePerPixel / cos(origin.latitude * pi / 180);
  return Offset(
    ((point.longitude - origin.longitude + 540) % 360 - 180) /
        longitudePerPixel,
    (point.latitude - origin.latitude) / latitudePerPixel,
  );
}

/// Keeps the road departure in view while the Web camera follows a raw fix.
double navigationDepartureZoom({
  required double normalZoom,
  required double latitude,
  required double distanceMeters,
  required double viewportShortSide,
}) {
  if (distanceMeters <= 0 || viewportShortSide <= 0) return normalZoom;
  final metersAtZoomZero = 156543.03392 * cos(latitude * pi / 180);
  final scale = metersAtZoomZero * viewportShortSide * 0.33 / distanceMeters;
  if (scale <= 0) return normalZoom;
  return (log(scale) / ln2).clamp(3.0, normalZoom).toDouble();
}

double navDistanceM(Point a, Point b) {
  final lat1 = a.latitude * pi / 180;
  final lat2 = b.latitude * pi / 180;
  final dlat = (b.latitude - a.latitude) * pi / 180;
  final dlon = (b.longitude - a.longitude) * pi / 180;
  final h =
      sin(dlat / 2) * sin(dlat / 2) +
      cos(lat1) * cos(lat2) * sin(dlon / 2) * sin(dlon / 2);
  return 2 * _kEarthRadius * asin(sqrt(h.clamp(0.0, 1.0)));
}

double navBearingDeg(Point a, Point b) {
  final lat1 = a.latitude * pi / 180;
  final lat2 = b.latitude * pi / 180;
  final dlon = (b.longitude - a.longitude) * pi / 180;
  final y = sin(dlon) * cos(lat2);
  final x = cos(lat1) * sin(lat2) - sin(lat1) * cos(lat2) * cos(dlon);
  return (atan2(y, x) * 180 / pi + 360) % 360;
}

CursorForecast resumeCursorForecast(CursorForecast forecast, Point displayed) {
  final route = PreparedRoute(forecast.path);
  final match = route.match(displayed);
  final remaining = route.remainingDistance(match);
  if (match.distanceFromRoute > 1.5 || remaining >= route.totalDistance) {
    return forecast;
  }
  if (remaining < 0.01) {
    return (path: [displayed], duration: Duration.zero);
  }
  return (
    path: [
      displayed,
      ...forecast.path.getRange(match.segment + 1, forecast.path.length),
    ],
    duration: forecast.duration * (remaining / route.totalDistance),
  );
}

List<Point> routeFromProgress(List<Point> path, double progress) {
  final lengths = PreparedRoute._buildSegmentLengths(path);
  var traveled = lengths.fold(0.0, (sum, length) => sum + length) * progress;
  for (var i = 0; i < lengths.length; i++) {
    final length = lengths[i];
    if (traveled < length) {
      final a = path[i];
      final b = path[i + 1];
      final t = traveled / length;
      return [
        Point(
          latitude: a.latitude + (b.latitude - a.latitude) * t,
          longitude: a.longitude + (b.longitude - a.longitude) * t,
        ),
        ...path.skip(i + 1),
      ];
    }
    traveled -= length;
  }
  return [path.last];
}

double _bearingDiff(double to, double from) => (to - from + 540) % 360 - 180;

bool _hasHeadSupport(
  List<Point> points,
  Point tip,
  Offset direction,
  double metersPerPixel,
  double minimumLength,
) {
  // Slight curvature is fine, but a second bend or a reversal beneath the
  // head would misrepresent the road. Allow a subpixel centerline deviation.
  const tolerance = 1.0;
  var previous = 0.0;
  for (final point in points.reversed) {
    final offset = _projectNear(tip, point, metersPerPixel);
    final back = -offset.dx * direction.dx - offset.dy * direction.dy;
    final across = offset.dx * direction.dy - offset.dy * direction.dx;
    if (across.abs() > tolerance || back < previous - tolerance) return false;
    previous = back;
  }
  return previous >= minimumLength - tolerance;
}

TurnDirection _classifyTurn(double diff) {
  final a = diff.abs();
  if (a > 150) return TurnDirection.uTurn;
  if (diff > 60) return TurnDirection.right;
  if (diff > 18) return TurnDirection.slightRight;
  if (diff < -60) return TurnDirection.left;
  if (diff < -18) return TurnDirection.slightLeft;
  return TurnDirection.straight;
}

String formatNavDistance(num meters, [AppStrings? s]) {
  final metersSign = s?.metersSign ?? 'm';
  final kmSign = s?.kmSign ?? 'km';
  if (!meters.isFinite || meters <= 0) return '0 $metersSign';
  if (meters < 1000) return '${(meters / 10).round() * 10} $metersSign';
  if (meters > 3000) return '${(meters / 1000).round()} $kmSign';
  final km = (meters / 1000).toStringAsFixed(1);
  return '${kmSign == 'км' ? km.replaceAll('.', ',') : km} $kmSign';
}

String formatPreviewDistance(num meters, [AppStrings? s]) {
  final metersSign = s?.metersSign ?? 'm';
  final kmSign = s?.kmSign ?? 'km';
  final value = meters.toDouble();
  if (value <= 0) return '0 $metersSign';
  if (value < 10) return '10 $metersSign';
  if (value < 1000) return '${(value ~/ 10) * 10} $metersSign';
  if (value < 10000) {
    final kmTenths = value ~/ 100;
    final whole = kmTenths ~/ 10;
    final fraction = kmTenths % 10;
    final separator = s?.kmSign == 'км' ? ',' : '.';
    return '$whole$separator$fraction $kmSign';
  }
  return '${value ~/ 1000} $kmSign';
}

String formatNavDuration(num seconds, [AppStrings? s]) {
  final minSign = s?.minutesSign ?? 'min';
  final hourSign = s?.hourSign ?? 'h';
  if (seconds < 3600) return '${(seconds / 60).round()} $minSign';
  final h = seconds ~/ 3600;
  final m = (seconds % 3600) ~/ 60;
  return m == 0 ? '$h $hourSign' : '$h $hourSign $m $minSign';
}
