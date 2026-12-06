import 'package:flutter_test/flutter_test.dart';
import 'package:mobile/core/utils/nav_math.dart';
import 'package:yandex_mapkit/yandex_mapkit.dart';

void main() {
  const points = [
    Point(latitude: 0, longitude: 0),
    Point(latitude: 0, longitude: .001),
    Point(latitude: 0, longitude: .003),
    Point(latitude: 0, longitude: .004),
  ];

  test('measures real traffic runs from the destination and caches them', () {
    final route = PreparedRoute(
      points,
      traffic: [RouteTraffic.free, RouteTraffic.severe, RouteTraffic.severe],
    );
    final runs = route.trafficOverview;
    expect(identical(route.trafficOverview, runs), isTrue);
    expect(runs.map((run) => run.traffic), [
      RouteTraffic.free,
      RouteTraffic.severe,
    ]);
    expect(
      runs.first.endRemainingMeters / route.totalDistance,
      closeTo(.75, .001),
    );
    expect(runs.last.endRemainingMeters, 0);
    expect(
      RouteTraffic.severe.colorFor(dark: false),
      RouteTraffic.heavy.colorFor(dark: false),
    );
  });

  test('a route without aligned traffic has one neutral run', () {
    final route = PreparedRoute(points, traffic: [RouteTraffic.free]);
    expect(route.trafficOverview.single, (
      endRemainingMeters: 0.0,
      traffic: RouteTraffic.unknown,
    ));
  });
}
