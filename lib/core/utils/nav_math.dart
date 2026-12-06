import 'dart:math';
import 'package:yandex_mapkit/yandex_mapkit.dart';
import '../localization/app_localizations.dart';

const _kEarthRadius = 6371000.0;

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
  final bool uTurnRight;
  final String? streetName;
  final ManeuverArrow? Function(double zoom)? _arrowAtZoom;

  const NavTurn(
    this.direction,
    this.distanceMeters, {
    this.uTurnRight = false,
    this.streetName,
  }) : _arrowAtZoom = null;

  NavTurn._(
    this.direction,
    this.distanceMeters,
    this._arrowAtZoom,
    this.uTurnRight, {
    this.streetName,
  });

  ManeuverArrow? arrowAtZoom(double zoom) => _arrowAtZoom?.call(zoom);
}

class ManeuverArrow {
  const ManeuverArrow({required this.shaft, required this.head});

  final List<Point> shaft;
  final List<Point> head;
}

enum RouteTraffic {
  unknown(0xff526377),
  free(0xff23945a),
  slow(0xffe9b326),
  heavy(0xffd74647),
  severe(0xff854228);

  const RouteTraffic(this.argb);
  final int argb;

  RouteTraffic get lineTraffic => this == severe ? heavy : this;

  int colorFor({required bool dark}) => switch ((this, dark)) {
    (unknown, false) => 0xff2672e9,
    (unknown, true) => 0xff648ff3,
    (free, false) => 0xff13c65b,
    (free, true) => 0xff38d67f,
    (slow, false) => 0xffffbd19,
    (slow, true) => 0xffffca4b,
    (heavy, false) => 0xfff03b44,
    (heavy, true) => 0xffff6265,
    (severe, false) => 0xfff03b44,
    (severe, true) => 0xffff6265,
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
  }) : points = List.unmodifiable(points),
       _segmentLengths = _buildSegmentLengths(points),
       _remainingAtPoint = _buildRemainingDistances(points),
       _turns = _buildTurns(points, firstUTurnIndex, firstUTurnRight),
       _traffic = traffic.length == points.length - 1
           ? List.unmodifiable(traffic)
           : const [],
       _trafficRunStarts = _buildTrafficRunStarts(traffic),
       _outgoingStreetNames = Map.unmodifiable(outgoingStreetNames);

  final List<Point> points;
  final List<double> _segmentLengths;
  final List<double> _remainingAtPoint;
  final List<_PreparedTurn> _turns;
  final List<RouteTraffic> _traffic;
  final List<int> _trafficRunStarts;
  final Map<double, String> _outgoingStreetNames;
  late final Map<int, String> _streetNamesByTurn = _matchStreetNames();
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
      (zoom) => _maneuverArrow(turnIndex, remaining, zoom),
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
  }) {
    final first = _nextTurnIndex(match);
    final remaining = remainingDistance(match);
    final arrows = <RouteManeuverArrow>[];
    for (var i = first; i < _turns.length; i++) {
      final index = _turns[i].pointIndex;
      if (near != null && navDistanceM(near, points[index]) > radiusMeters) {
        continue;
      }
      final arrow = _maneuverArrow(i, remaining, zoom);
      if (arrow != null) {
        arrows.add((id: index, primary: i == first, arrow: arrow));
      }
    }
    return arrows;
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

  List<NavigationRouteLine> get fullLines => isValid
      ? remainingLines(
          RouteMatch(
            segment: 0,
            t: 0,
            projectedPoint: points.first,
            distanceFromRoute: 0,
          ),
        )
      : const [];

  List<NavigationRouteLine> remainingLines(RouteMatch match) {
    if (!isValid) return const [];
    final lines = <NavigationRouteLine>[];
    var start = match.segment;
    var point = match.projectedPoint;
    while (start < points.length - 1) {
      final traffic = _traffic.isEmpty
          ? RouteTraffic.unknown
          : _traffic[start].lineTraffic;
      var end = points.length - 1;
      if (_traffic.isNotEmpty) {
        end = start + 1;
        while (end < _traffic.length && _traffic[end].lineTraffic == traffic) {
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
    return lines;
  }

  ManeuverArrow? _maneuverArrow(int turnIndex, double remaining, double zoom) {
    final index = _turns[turnIndex].pointIndex;
    if (index == 0) return null;
    final turn = _remainingAtPoint[index];
    final metersPerPixel =
        2 *
        pi *
        _kEarthRadius *
        cos(points[index].latitude * pi / 180) /
        (256 * pow(2, zoom));
    if (!metersPerPixel.isFinite || metersPerPixel <= 0) return null;

    final previousTurnDistance = turnIndex == 0
        ? totalDistance
        : _remainingAtPoint[_turns[turnIndex - 1].pointIndex];
    final nextTurnDistance = turnIndex + 1 == _turns.length
        ? 0.0
        : _remainingAtPoint[_turns[turnIndex + 1].pointIndex];
    final startDistance = min(
      min(remaining, previousTurnDistance),
      turn + 21 * metersPerPixel,
    );
    final endDistance = max(nextTurnDistance, turn - 17 * metersPerPixel);
    // At overview scales, a short leg cannot fit a readable arrowhead.
    if (turn - endDistance < 12 * metersPerPixel) return null;
    final headBaseDistance = endDistance + 10 * metersPerPixel;
    final shaftEndDistance = endDistance + 8 * metersPerPixel;
    final pointsAlongTurn = <Point>[
      _pointAtRemainingDistance(startDistance, index),
    ];
    var first = index;
    while (first > 0 && _remainingAtPoint[first - 1] < startDistance) {
      first--;
    }
    for (var i = first; i < points.length; i++) {
      final distance = _remainingAtPoint[i];
      if (distance <= shaftEndDistance) break;
      if (distance < startDistance) pointsAlongTurn.add(points[i]);
    }
    final tip = _pointAtRemainingDistance(endDistance, index);
    final base = _pointAtRemainingDistance(headBaseDistance, index);
    final bearing = navBearingDeg(base, tip);
    pointsAlongTurn.add(_pointAtRemainingDistance(shaftEndDistance, index));
    return ManeuverArrow(
      shaft: pointsAlongTurn,
      head: [
        tip,
        _pointAlongBearing(base, bearing - 90, 6 * metersPerPixel),
        _pointAlongBearing(base, bearing + 90, 6 * metersPerPixel),
      ],
    );
  }

  Point _pointAtRemainingDistance(double distance, int hint) {
    var i = hint;
    while (i > 0 && _remainingAtPoint[i] < distance) {
      i--;
    }
    while (i < points.length - 2 && _remainingAtPoint[i + 1] > distance) {
      i++;
    }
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

  RouteMatch _matchRange(Point point, int start, int end) {
    var bestSegment = start;
    var bestT = 0.0;
    var bestDistance = double.infinity;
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
        t = t.clamp(0.0, 1.0);
      }
      final projected = Point(
        latitude: a.latitude + t * dy,
        longitude: a.longitude + t * (b.longitude - a.longitude),
      );
      final distance = navDistanceM(point, projected);
      if (distance < bestDistance) {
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
      if (i > 0 && traffic[i].lineTraffic != traffic[i - 1].lineTraffic) {
        start = i;
      }
      starts.add(start);
    }
    return starts;
  }

  static List<double> _buildRemainingDistances(List<Point> points) {
    if (points.isEmpty) return const [];
    final result = List<double>.filled(points.length, 0);
    for (var i = points.length - 2; i >= 0; i--) {
      result[i] = result[i + 1] + navDistanceM(points[i], points[i + 1]);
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

Point _pointAlongBearing(Point point, double bearing, double meters) {
  final radians = bearing * pi / 180;
  final offset = meters * 180 / (_kEarthRadius * pi);
  return Point(
    latitude: point.latitude + cos(radians) * offset,
    longitude:
        point.longitude +
        sin(radians) * offset / max(0.0001, cos(point.latitude * pi / 180)),
  );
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
