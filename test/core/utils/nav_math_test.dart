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
    test('projects a moving cursor up to the next maneuver only', () {
      final route = PreparedRoute(const [
        Point(latitude: 0, longitude: 0),
        Point(latitude: 0, longitude: 0.001),
        Point(latitude: 0.001, longitude: 0.001),
      ]);
      final fix = route.match(const Point(latitude: 0, longitude: 0.0009));
      final forecast = route.cursorForecast(fix, speedMps: 20, heading: 90)!;

      expect(forecast.path.first, fix.projectedPoint);
      expect(forecast.path.last, route.points[1]);
      expect(forecast.duration.inMilliseconds, closeTo(556, 1));
      expect(route.cursorForecast(fix, speedMps: 0, heading: 90), isNull);
      expect(route.cursorForecast(fix, speedMps: 20, heading: 270), isNull);
    });

    test('keeps the displayed progress when a moving fix repeats', () {
      final route = PreparedRoute(const [
        Point(latitude: 0, longitude: 0),
        Point(latitude: 0, longitude: 0.001),
      ]);
      final fix = route.match(route.points.first);
      final forecast = route.cursorForecast(fix, speedMps: 10, heading: 90)!;
      final displayed = routeFromProgress(forecast.path, 0.5).first;
      final resumed = resumeCursorForecast(forecast, displayed);

      expect(resumed.path.first, displayed);
      expect(resumed.path.last, forecast.path.last);
      expect(resumed.duration, const Duration(milliseconds: 800));
      expect(
        resumeCursorForecast(forecast, forecast.path.last).duration,
        Duration.zero,
      );
    });

    test('draws each upcoming maneuver with stable IDs as turns pass', () {
      final route = PreparedRoute(const [
        Point(latitude: 0, longitude: 0),
        Point(latitude: 0.001, longitude: 0),
        Point(latitude: 0.001, longitude: 0.001),
        Point(latitude: 0.002, longitude: 0.001),
      ]);
      final before = route.maneuverArrows(route.match(route.points.first), 17);
      final after = route.maneuverArrows(
        route.match(const Point(latitude: 0.001, longitude: 0.0003)),
        17,
      );

      expect(before.map((arrow) => arrow.id), [1, 2]);
      expect(before.map((arrow) => arrow.primary), [true, false]);
      expect(after.single.id, 2);
      expect(after.single.primary, isTrue);
    });

    test('uses an explicit first U-turn on a rounded route', () {
      const points = [
        Point(latitude: 0, longitude: 0),
        Point(latitude: 0.001, longitude: 0),
        Point(latitude: 0.002, longitude: 0.0002),
        Point(latitude: 0.002, longitude: 0.002),
        Point(latitude: 0.001, longitude: 0.002),
      ];
      final route = PreparedRoute(points, firstUTurnIndex: 2);
      final match = route.match(points.first);
      expect(route.nextTurn(match)?.direction, TurnDirection.uTurn);
      expect(route.maneuverArrows(match, 17).first.id, 2);
    });

    test('prompts immediately for an explicit U-turn at the origin', () {
      final route = PreparedRoute(const [
        Point(latitude: 0, longitude: 0),
        Point(latitude: 0, longitude: 0.001),
        Point(latitude: 0.001, longitude: 0.001),
      ], firstUTurnIndex: 0);
      final starting = route.match(route.points.first);
      expect(route.nextTurn(starting)?.direction, TurnDirection.uTurn);
      expect(route.nextTurn(starting)?.distanceMeters, 0);
      final advancing = route.match(
        const Point(latitude: 0, longitude: 0.0003),
      );
      expect(route.nextTurn(advancing)?.direction, TurnDirection.left);
    });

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
      final tip = arrow.outline.reduce(
        (a, b) => a.longitude > b.longitude ? a : b,
      );
      expect(tip.latitude, closeTo(route.points[1].latitude, 1e-10));
      expect(tip.longitude, greaterThan(0));
      expect(arrow.outline.length, greaterThan(12));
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

      double height(ManeuverArrow arrow) {
        final values = arrow.outline.map((point) => point.latitude).toList()
          ..sort();
        return values.last - values.first;
      }

      expect(height(overview) / height(close), closeTo(16, 0.01));
    });

    test(
      'hides a short maneuver at overview zoom and stops at the next bend',
      () {
        final route = PreparedRoute(const [
          Point(latitude: 0, longitude: 0),
          Point(latitude: 0.003, longitude: 0),
          Point(latitude: 0.003, longitude: 0.00023),
          Point(latitude: 0.006, longitude: 0.00023),
        ]);
        final turn = route.nextTurn(route.match(route.points.first))!;

        expect(turn.arrowAtZoom(15), isNull);
        expect(turn.arrowAtZoom(17), isNull);
        final close = turn.arrowAtZoom(18)!;
        final furthest = close.outline
            .map((point) => point.longitude)
            .reduce((a, b) => a > b ? a : b);
        expect(furthest, greaterThan(0));
        expect(furthest, lessThanOrEqualTo(route.points[2].longitude));
      },
    );

    test('only draws provider-annotated maneuvers when supplied', () {
      const points = [
        Point(latitude: 0, longitude: 0),
        Point(latitude: 0.002, longitude: 0),
        Point(latitude: 0.002, longitude: 0.002),
        Point(latitude: 0.004, longitude: 0.002),
      ];
      final route = PreparedRoute(points, maneuverPositions: const [2]);
      final match = route.match(points.first);
      expect(route.nextTurn(match)?.direction, TurnDirection.right);
      expect(route.maneuverArrows(match, 17).single.id, 2);
      final unannotated = PreparedRoute(points, maneuverPositions: const []);
      expect(unannotated.maneuverArrows(match, 17), isEmpty);
    });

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
        final sameFix = route.match(
          const Point(latitude: 0.0003, longitude: 0.0015),
        );
        expect(route.remainingLines(sameFix), same(lines));
        final advanced = route.match(
          const Point(latitude: 0, longitude: 0.0017),
        );
        expect(route.remainingLines(advanced), isNot(same(lines)));
        expect(
          route.remainingLines(advanced).first.points.first,
          advanced.projectedPoint,
        );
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
