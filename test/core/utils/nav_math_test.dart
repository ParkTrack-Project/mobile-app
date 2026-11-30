import 'package:flutter_test/flutter_test.dart';
import 'package:mobile/core/localization/app_localizations.dart';
import 'package:mobile/core/utils/nav_math.dart';
import 'package:yandex_mapkit/yandex_mapkit.dart';

void main() {
  group('formatNavDistance', () {
    test('rounds meters and kilometers for Russian labels', () {
      final s = AppStrings.ru;

      expect(formatNavDistance(0, s), '0 м');
      expect(formatNavDistance(9, s), '10 м');
      expect(formatNavDistance(237, s), '240 м');
      expect(formatNavDistance(999, s), '1000 м');
      expect(formatNavDistance(1000, s), '1,0 км');
      expect(formatNavDistance(1600, s), '1,6 км');
      expect(formatNavDistance(2400, s), '2,4 км');
      expect(formatNavDistance(3000, s), '3,0 км');
      expect(formatNavDistance(3001, s), '3 км');
      expect(formatNavDistance(9999, s), '10 км');
      expect(formatNavDistance(10000, s), '10 км');
      expect(formatNavDistance(10600, s), '11 км');
    });

    test('uses an English decimal separator', () {
      final s = AppStrings.en;

      expect(formatNavDistance(1600, s), '1.6 km');
      expect(formatNavDistance(10600, s), '11 km');
    });
  });

  group('PreparedRoute', () {
    test('precomputes distance and returns decreasing remaining distance', () {
      final route = PreparedRoute(const [
        Point(latitude: 0, longitude: 0),
        Point(latitude: 0, longitude: 0.001),
        Point(latitude: 0, longitude: 0.002),
      ]);

      final first = route.match(const Point(latitude: 0, longitude: 0.00025));
      final second = route.match(
        const Point(latitude: 0, longitude: 0.0015),
        hintSegment: first.segment,
      );

      expect(route.totalDistance, closeTo(222.4, 1));
      expect(first.segment, 0);
      expect(second.segment, 1);
      expect(
        route.remainingDistance(second),
        lessThan(route.remainingDistance(first)),
      );
    });

    test('precomputes the next turn', () {
      final route = PreparedRoute(const [
        Point(latitude: 0, longitude: 0),
        Point(latitude: 0.001, longitude: 0),
        Point(latitude: 0.001, longitude: 0.001),
      ]);

      final match = route.match(const Point(latitude: 0.0002, longitude: 0));
      final turn = route.nextTurn(match);

      expect(turn, isNotNull);
      expect(turn!.direction, TurnDirection.right);
      expect(turn.distanceMeters, closeTo(89, 2));
      final arrow = turn.arrowAtZoom(17)!;
      expect(arrow.shaft, contains(route.points[1]));
      expect(arrow.head, hasLength(3));
      expect(arrow.shaft.last.longitude, greaterThan(arrow.head[1].longitude));
      expect(arrow.shaft.last.longitude, lessThan(arrow.head.first.longitude));
    });

    test('keeps the maneuver arrow the same screen size across zooms', () {
      final route = PreparedRoute(const [
        Point(latitude: 0, longitude: 0),
        Point(latitude: 0.003, longitude: 0),
        Point(latitude: 0.003, longitude: 0.003),
      ]);
      final turn = route.nextTurn(route.match(route.points.first))!;
      final overview = turn.arrowAtZoom(15)!;
      final close = turn.arrowAtZoom(19)!;

      expect(overview.shaft, contains(route.points[1]));
      expect(close.shaft, contains(route.points[1]));
      expect(
        navDistanceM(overview.head[1], overview.head[2]) /
            navDistanceM(close.head[1], close.head[2]),
        closeTo(16, 0.01),
      );
    });

    test(
      'hides a short maneuver at overview zoom and stops at the next bend',
      () {
        final route = PreparedRoute(const [
          Point(latitude: 0, longitude: 0),
          Point(latitude: 0.003, longitude: 0),
          Point(latitude: 0.003, longitude: 0.00015),
          Point(latitude: 0.006, longitude: 0.00015),
        ]);
        final turn = route.nextTurn(route.match(route.points.first))!;

        expect(turn.arrowAtZoom(15), isNull);
        final close = turn.arrowAtZoom(17)!;
        expect(navDistanceM(close.head.first, route.points[2]), lessThan(0.01));
      },
    );

    test(
      'clips the traversed line and preserves traffic on remaining edges',
      () {
        final route = PreparedRoute(
          const [
            Point(latitude: 0, longitude: 0),
            Point(latitude: 0, longitude: 0.001),
            Point(latitude: 0, longitude: 0.002),
            Point(latitude: 0, longitude: 0.003),
          ],
          traffic: const [
            RouteTraffic.free,
            RouteTraffic.free,
            RouteTraffic.heavy,
          ],
        );
        final match = route.match(
          const Point(latitude: 0.0002, longitude: 0.0015),
        );
        final lines = route.remainingLines(match);
        expect(lines.map((line) => line.traffic), [
          RouteTraffic.free,
          RouteTraffic.heavy,
        ]);
        expect(lines.first.startSegment, 0);
        expect(lines.first.points, [match.projectedPoint, route.points[2]]);
        expect(lines.last.points.last, route.points.last);
      },
    );

    test('falls back to a full scan after a large position jump', () {
      final points = List.generate(
        101,
        (index) => Point(latitude: 0, longitude: index * 0.001),
      );
      final route = PreparedRoute(points);

      final match = route.match(
        const Point(latitude: 0, longitude: 0.0905),
        hintSegment: 0,
      );

      expect(match.segment, 90);
      expect(match.distanceFromRoute, lessThan(1));
    });
  });
}
