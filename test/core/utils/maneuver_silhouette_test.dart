import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:mobile/core/utils/maneuver_silhouette.dart';
import 'package:mobile/core/utils/nav_math.dart';
import 'package:yandex_mapkit/yandex_mapkit.dart';

void main() {
  test('switches visibility once in each direction across the zoom band', () {
    var visible = false;
    final states = [
      for (final span in [
        2400.0,
        2200.0,
        2100.0,
        2150.0,
        2300.0,
        2301.0,
        2200.0,
        2099.0,
      ])
        visible = NavigationMapStyle.showManeuvers(span, wasVisible: visible),
    ];
    expect(states, [false, false, true, true, true, false, false, true]);
  });

  test('counts the rounded tail in the projected centerline length limit', () {
    ManeuverSilhouette? build(double length) => ManeuverSilhouette.build(
      route: [Offset(7 - length, 0), const Offset(-25, 0)],
      direction: const Offset(1, 0),
      shaftWidth: NavigationMapStyle.arrowShaftWidth,
      headWidth: NavigationMapStyle.arrowHeadWidth,
      headLength: NavigationMapStyle.arrowHeadLength,
      outlineWidth: NavigationMapStyle.arrowOutlineWidth,
      turnRadius: NavigationMapStyle.arrowTurnRadius,
      maximumLength: NavigationMapStyle.maximumArrowLength,
    );
    expect(build(55.99), isNotNull);
    expect(build(56.01), isNull);
  });

  test('keeps the first arrow when the route returns to the same turn', () {
    const points = [
      Point(latitude: 0, longitude: 0),
      Point(latitude: 0.001, longitude: 0),
      Point(latitude: 0.001, longitude: 0.001),
      Point(latitude: 0, longitude: 0.001),
      Point(latitude: 0, longitude: 0),
      Point(latitude: 0.001, longitude: 0),
      Point(latitude: 0.001, longitude: 0.001),
    ];
    final route = PreparedRoute(points, maneuverPositions: const [1, 5]);
    final first = route.match(points.first);
    for (final zoom in [16.0, 17.5, 21.0]) {
      expect(route.maneuverArrows(first, zoom).map((arrow) => arrow.id), [1]);
    }

    final later = RouteMatch(
      segment: 4,
      t: 0,
      projectedPoint: points[4],
      distanceFromRoute: 0,
    );
    expect(route.maneuverArrows(later, 17).single.id, 5);
  });

  test('keeps one simple ring through a hairpin', () {
    const points = [
      Point(latitude: 0, longitude: 0),
      Point(latitude: 0.001, longitude: 0),
      Point(latitude: 0.00127, longitude: 0.00018),
      Point(latitude: 0.001, longitude: 0.00036),
      Point(latitude: -0.001, longitude: 0.00036),
    ];
    final route = PreparedRoute(points, maneuverPositions: const [2]);
    final match = route.match(points.first);
    for (final zoom in [16.0, 17.5, 21.0]) {
      final ring = route.maneuverArrows(match, zoom).single.arrow.outline;
      expect(ring.length, greaterThan(8));
      for (var i = 0; i < ring.length; i++) {
        final a = ring[i];
        final b = ring[(i + 1) % ring.length];
        expect(navDistanceM(a, b), greaterThan(0.0001));
        for (var j = i + 2; j < ring.length; j++) {
          if (i == 0 && j == ring.length - 1) continue;
          final c = ring[j];
          final d = ring[(j + 1) % ring.length];
          expect(
            _side(a, b, c) * _side(a, b, d) < 0 &&
                _side(c, d, a) * _side(c, d, b) < 0,
            isFalse,
            reason: 'Intersecting edges at zoom $zoom',
          );
        }
      }
    }
  });

  test('keeps the first of two turns on a short connecting leg', () {
    const points = [
      Point(latitude: 0, longitude: -0.001),
      Point(latitude: 0, longitude: 0),
      Point(latitude: 0.00025, longitude: 0),
      Point(latitude: 0.00025, longitude: 0.001),
    ];
    final route = PreparedRoute(points, maneuverPositions: const [1, 2]);
    final first = route.match(points.first);
    final between = route.match(const Point(latitude: 0.0001, longitude: 0));
    expect(route.maneuverArrows(first, 17.5).single.id, 1);
    expect(route.maneuverArrows(between, 17.5).single.id, 2);
  });

  test('points back along a retraced route after a U-turn', () {
    const points = [
      Point(latitude: 0, longitude: 0),
      Point(latitude: 0.001, longitude: 0),
      Point(latitude: 0, longitude: 0),
    ];
    final route = PreparedRoute(points, firstUTurnIndex: 1);
    final match = route.match(points.first);
    final ring = route.maneuverArrows(match, 17).single.arrow.outline;
    final tip = ring.reduce((a, b) => a.latitude < b.latitude ? a : b);
    expect(tip.longitude, closeTo(0, 1e-10));
    expect(tip.latitude, lessThan(points[1].latitude));
  });

  test('points down the exit leg of a roundabout across scales', () {
    const points = [
      Point(latitude: 0, longitude: -0.002),
      Point(latitude: 0, longitude: -0.0002),
      Point(latitude: -0.00014, longitude: -0.00014),
      Point(latitude: -0.0002, longitude: 0),
      Point(latitude: -0.00014, longitude: 0.00014),
      Point(latitude: 0, longitude: 0.0002),
      Point(latitude: 0, longitude: 0.002),
    ];
    final route = PreparedRoute(points, maneuverPositions: const [5]);
    final match = route.match(points.first);
    for (final zoom in [16.0, 17.5, 21.0]) {
      final ring = route.maneuverArrows(match, zoom).single.arrow.outline;
      final tip = ring.reduce((a, b) => a.longitude > b.longitude ? a : b);
      expect(tip.longitude, greaterThan(points[5].longitude));
      expect(tip.latitude, closeTo(0, 1e-10));
      expect(ring.any((vertex) => vertex.latitude < 0), isTrue);
    }
  });

  test('keeps a right turn compact and aligned at fractional zooms', () {
    const points = [
      Point(latitude: 61.78, longitude: 34.35),
      Point(latitude: 61.784, longitude: 34.35),
      Point(latitude: 61.784, longitude: 34.358),
    ];
    final route = PreparedRoute(points, maneuverPositions: const [1]);
    final match = route.match(points.first);
    for (final zoom in [14.75, 15.625, 16.25, 17.375, 18.875, 20.25]) {
      final arrow = route.maneuverArrows(match, zoom).single.arrow;
      final tip = arrow.outline.reduce(
        (a, b) => a.longitude > b.longitude ? a : b,
      );
      final projected =
          navDistanceM(points[1], tip) /
          NavigationMapStyle.metersPerLogicalPixel(points[1].latitude, zoom);
      expect(tip.latitude, closeTo(points[1].latitude, 1e-8));
      final width = NavigationMapStyle.routeWidth;
      expect(projected / width, inInclusiveRange(1.4, 1.8));
      final tail = arrow.outline.reduce(
        (a, b) => a.latitude < b.latitude ? a : b,
      );
      final incoming =
          navDistanceM(points[1], tail) /
          NavigationMapStyle.metersPerLogicalPixel(points[1].latitude, zoom);
      expect(incoming / width, inInclusiveRange(0.9, 1.2));
    }
  });

  test('hides when a second bend blocks a head within the length budget', () {
    const points = [
      Point(latitude: -0.001, longitude: 0),
      Point(latitude: 0, longitude: 0),
      Point(latitude: 0, longitude: 0.00012),
      Point(latitude: 0.00012, longitude: 0.00012),
      Point(latitude: 0.00012, longitude: 0.0009),
    ];
    final route = PreparedRoute(points, maneuverPositions: const [1]);
    final match = route.match(points.first);
    expect(route.maneuverArrows(match, 17), isEmpty);
    expect(route.maneuverArrows(match, 19), isNotEmpty);
  });

  test('keeps the tip on the exit tangent through an acute turn', () {
    const points = [
      Point(latitude: -0.001, longitude: 0),
      Point(latitude: 0, longitude: 0),
      Point(latitude: -0.0007, longitude: 0.00072),
    ];
    final route = PreparedRoute(points, maneuverPositions: const [1]);
    final match = route.match(points.first);
    for (final zoom in [16.4, 17.6, 19.25]) {
      final ring = route.maneuverArrows(match, zoom).single.arrow.outline;
      final tip = ring.reduce(
        (a, b) =>
            a.longitude * 0.00072 - a.latitude * 0.0007 >
                b.longitude * 0.00072 - b.latitude * 0.0007
            ? a
            : b,
      );
      expect(tip.longitude, greaterThan(0));
      expect(tip.latitude / tip.longitude, closeTo(-0.0007 / 0.00072, 1e-6));
    }
  });
}

double _side(Point a, Point b, Point p) =>
    (b.longitude - a.longitude) * (p.latitude - a.latitude) -
    (b.latitude - a.latitude) * (p.longitude - a.longitude);
