import 'package:flutter_test/flutter_test.dart';
import 'package:mobile/core/services/yandex_web_route.dart';
import 'package:mobile/presentation/screens/map/route_alternatives.dart';
import 'package:yandex_mapkit/yandex_mapkit.dart';

Point point(double lat, double lon) => Point(latitude: lat, longitude: lon);

YandexRoute route(double offset, double seconds, {bool dense = false}) {
  return YandexRoute(
    points: [
      point(61, 34),
      if (dense) point(61, 34.005),
      point(61, 34.01),
      point(61 + offset, 34.02),
      point(61, 34.03),
    ],
    durationSeconds: seconds,
    distanceMeters: 1700,
  );
}

void main() {
  test(
    'single option is recommended and duplicates with denser vertices are removed',
    () {
      final list = routeOptions([route(0, 100), route(0, 101, dense: true)]);
      expect(list, hasLength(1));
      expect(list.single.recommended, isTrue);
      expect(list.single.route.durationSeconds, 100);
    },
  );

  test(
    'keeps recommendation first and orders two distinct alternatives by duration',
    () {
      final list = routeOptions([
        route(0, 100),
        route(.003, 150),
        route(-.003, 95),
        route(.006, 170),
      ]);
      expect(list.map((option) => option.route.durationSeconds), [
        100,
        95,
        150,
      ]);
      expect(list.skip(1).every((option) => !option.recommended), isTrue);
    },
  );

  test(
    'a shared segment keeps selection and a diverging segment selects the alternative',
    () {
      final list = routeOptions([route(0, 100), route(.003, 150)]);
      expect(
        hitTestRouteOptions(point(61, 34.005), list, list.first, 60),
        isNull,
      );
      expect(
        hitTestRouteOptions(point(61.003, 34.02), list, list.first, 60),
        list.last,
      );
    },
  );

  test('joins near departure only and rejects a conflicting moving course', () {
    final option = routeOptions([route(0, 100)]).single;
    expect(option.canJoin(point(61, 34.001), accuracy: 10, course: 90), isTrue);
    expect(
      option.canJoin(point(61, 34.001), accuracy: 10, course: 270),
      isFalse,
    );
    expect(option.canJoin(point(61, 34.02), accuracy: 10), isFalse);
    expect(option.canJoin(point(61.006, 34.001), accuracy: 5), isFalse);
  });
}
