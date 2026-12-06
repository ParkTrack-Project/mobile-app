import 'package:flutter_test/flutter_test.dart';
import 'package:mobile/core/utils/nav_math.dart';
import 'package:yandex_mapkit/yandex_mapkit.dart';

void main() {
  const points = [
    Point(latitude: 0, longitude: 0),
    Point(latitude: 0.001, longitude: 0),
    Point(latitude: 0.001, longitude: 0.001),
    Point(latitude: 0.002, longitude: 0.001),
  ];

  test('uses the outgoing name of the indicated maneuver and advances it', () {
    final route = PreparedRoute(
      points,
      outgoingStreetNames: {
        1: 'Bahnhofstraße',
        1.5: 'Unrelated connector',
        2: 'Лесная улица',
      },
    );

    expect(
      route.nextTurn(route.match(points.first))?.streetName,
      'Bahnhofstraße',
    );
    final afterFirstTurn = route.match(
      const Point(latitude: 0.001, longitude: 0.0005),
    );
    expect(route.nextTurn(afterFirstTurn)?.streetName, 'Лесная улица');
  });

  test('omits a name when the source does not match the indicated turn', () {
    final route = PreparedRoute(
      points,
      outgoingStreetNames: {
        1: '   ',
        1.5: 'Unrelated connector',
        2: 'Later street',
      },
    );
    expect(route.nextTurn(route.match(points.first))?.streetName, isNull);
  });
}
