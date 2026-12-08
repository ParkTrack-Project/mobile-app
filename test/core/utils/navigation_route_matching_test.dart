import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:mobile/core/utils/nav_math.dart';
import 'package:mobile/core/utils/navigation_route_matching.dart';
import 'package:yandex_mapkit/yandex_mapkit.dart';

Point _point(double x, double y) =>
    Point(latitude: y / 111195, longitude: x / 111195);

void main() {
  test('tracks nearby return segments by reachable route distance', () {
    final route = PreparedRoute([
      _point(0, 0),
      _point(120, 0),
      _point(120, 8),
      _point(0, 8),
    ]);
    final matcher = NavigationRouteMatcher();
    final start = DateTime.utc(2025);
    final initial = _point(40, 0);
    matcher.confirm(route.nearestMatch(initial), initial, start, 5);
    for (final (index, x) in [40.0, 41.0, 42.0, 41.0, 39.0].indexed) {
      final time = start.add(Duration(seconds: index + 1));
      final fix = _point(x, 5);
      expect(route.nearestMatch(fix).segment, 2);
      final observation = matcher.observe(route, fix, time: time, accuracy: 5);
      expect(observation.match.segment, 0);
      expect(route.progressAt(observation.match), closeTo(x, .1));
      matcher.confirm(observation.match, fix, time, 5);
    }
  });

  test('requires repeated precise evidence for a distant rematch', () {
    final route = PreparedRoute([
      _point(0, 0),
      _point(250, 0),
      _point(250, 80),
      _point(0, 80),
    ]);
    final matcher = NavigationRouteMatcher();
    final start = DateTime.utc(2025);
    final initial = _point(40, 0);
    matcher.confirm(route.nearestMatch(initial), initial, start, 5);
    RouteObservation at(double x, double y, int second) => matcher.observe(
      route,
      _point(x, y),
      time: start.add(Duration(seconds: second)),
      accuracy: 5,
    );
    expect(at(41, 80, 1).pendingRematch, isTrue);
    expect(at(42, 0, 2).match.segment, 0);
    expect(at(43, 175, 3).routeOffset, greaterThan(60));
    expect(at(44, 80, 4).pendingRematch, isTrue);
    expect(at(45, 80, 5).pendingRematch, isTrue);
    final recovered = at(46, 80, 6);
    expect(recovered.pendingRematch, isFalse);
    expect(recovered.match.segment, 2);
  });

  test(
    'selects the outgoing direction after an intentional overlapping U-turn',
    () {
      final incomingEnd = _point(50, -94);
      final route = PreparedRoute(
        [_point(0, 0), incomingEnd, _point(0, 0)],
        firstUTurnIndex: 1,
        firstUTurnRight: true,
      );
      final matcher = NavigationRouteMatcher();
      final start = DateTime.utc(2025);
      final beforeTurn = _point(40, -75);
      matcher.confirm(route.nearestMatch(beforeTurn), beforeTurn, start, 5);

      final outgoing = _point(25, -47);
      final observation = matcher.observe(
        route,
        outgoing,
        time: start.add(const Duration(seconds: 2)),
        accuracy: 5,
        fix: Position(
          latitude: outgoing.latitude,
          longitude: outgoing.longitude,
          timestamp: start.add(const Duration(seconds: 2)),
          accuracy: 5,
          altitude: 0,
          altitudeAccuracy: 0,
          heading: 332,
          headingAccuracy: 5,
          speed: 8,
          speedAccuracy: .1,
          isMocked: false,
        ),
      );

      expect(observation.match.segment, 1);
      expect(route.progressAt(observation.match), greaterThan(110));
      expect(
        route.nextTurn(observation.match)?.direction,
        isNot(TurnDirection.uTurn),
      );
    },
  );
}
