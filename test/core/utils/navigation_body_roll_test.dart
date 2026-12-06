import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:mobile/core/utils/nav_math.dart';
import 'package:mobile/core/utils/navigation_body_roll.dart';
import 'package:yandex_mapkit/yandex_mapkit.dart';

const turn = Point(latitude: .0002, longitude: 0);
const approach = Point(latitude: .00014, longitude: 0);
const start = Point(latitude: 0, longitude: 0);

double sample(
  NavigationBodyRoll controller,
  PreparedRoute route,
  Point point,
  int ms,
  double heading, {
  double speed = 32,
  bool trusted = true,
}) => controller.observe(
  fixMicros: ms * 1000,
  speedKmh: speed,
  headingDegrees: heading,
  route: route,
  match: route.match(point),
  reliable: trusted,
);

void main() {
  test('leans inward on direction-confirmed corners and respects the cap', () {
    for (final side in [-1, 1]) {
      final route = PreparedRoute([
        start,
        turn,
        Point(latitude: turn.latitude, longitude: .0003 * side),
      ]);
      final roll = NavigationBodyRoll();
      expect(sample(roll, route, approach, 1000, side == 1 ? 355 : 5), 0);
      final result = sample(
        roll,
        route,
        Point(latitude: turn.latitude, longitude: .00004 * side),
        2200,
        side == 1 ? 38 : 322,
      );
      expect(result.sign, -side);
      expect(result.abs(), inInclusiveRange(3 * pi / 180, 6 * pi / 180));
    }
  });

  test('straight geometry rejects apparent turns from heading noise', () {
    final route = PreparedRoute([start, turn]);
    final roll = NavigationBodyRoll();
    sample(roll, route, start, 1000, 10);
    expect(sample(roll, route, approach, 2000, 330), 0);
  });

  test('stops, reroutes, stale fixes, and lost confidence reset roll', () {
    final route = PreparedRoute([
      start,
      turn,
      const Point(latitude: .0002, longitude: .0003),
    ]);
    const exit = Point(latitude: .0002, longitude: .00004);
    final roll = NavigationBodyRoll();
    sample(roll, route, approach, 1000, 0);
    final moving = sample(roll, route, exit, 2000, 45);
    expect(moving, isNegative);
    expect(sample(roll, route, exit, 2000, 10), moving);
    expect(sample(roll, route, exit, 2500, 45, speed: 0), 0);
    expect(sample(roll, route, exit, 2600, 50, trusted: false), 0);
    expect(sample(roll, PreparedRoute(route.points), exit, 2700, 70), 0);
    expect(sample(roll, route, exit, 9000, 70), 0);
  });
}
