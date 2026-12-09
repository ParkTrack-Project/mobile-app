import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:mobile/core/utils/navigation_movement.dart';
import 'package:yandex_mapkit/yandex_mapkit.dart';

void main() {
  test(
    'uses native Fused speed and bearing before a movement history exists',
    () {
      final estimator = NavigationMovementEstimator();
      const point = Point(latitude: 0, longitude: 0);
      final moving = Position(
        latitude: 0,
        longitude: 0,
        timestamp: DateTime.utc(2025),
        accuracy: 80,
        altitude: 0,
        altitudeAccuracy: 0,
        heading: 120,
        headingAccuracy: 50,
        speed: 12.5,
        speedAccuracy: 5.5,
      );
      final result = estimator.update(
        moving,
        point,
        source: 'android-fused',
        preferNativeMeasurements: true,
      );
      expect(result.speedMps, 12.5);
      expect(result.heading, 120);
      expect(result.stationary, isFalse);
    },
  );

  for (final kmh in [5, 10, 15, 20, 25, 80]) {
    test(
      'estimates $kmh km/h from accepted fixes with missing native speed',
      () {
        final estimator = NavigationMovementEstimator();
        NavigationMovement? latest;
        final speed = kmh / 3.6;
        for (var i = 0; i <= 8; i++) {
          final distance = i * .4 * speed;
          latest = _observe(estimator, i * 400, distance);
        }
        expect(latest!.speedMps, closeTo(speed, .15));
        expect(latest.stationary, isFalse);

        final switched = _observe(
          estimator,
          3600,
          3.2 * speed + 35,
          source: 'android-gps',
        );
        expect(switched.speedMps, closeTo(speed, .15));
        expect(switched.accelerationMps2, isNull);
      },
    );
  }
}

NavigationMovement _observe(
  NavigationMovementEstimator estimator,
  int milliseconds,
  double meters, {
  String source = 'android-network',
}) {
  final time = DateTime.utc(2025).add(Duration(milliseconds: milliseconds));
  final point = Point(latitude: 0, longitude: meters / 111195);
  return estimator.update(
    Position(
      latitude: point.latitude,
      longitude: point.longitude,
      timestamp: time,
      accuracy: 5,
      altitude: 0,
      altitudeAccuracy: 0,
      heading: -1,
      headingAccuracy: 0,
      speed: -1,
      speedAccuracy: 0,
    ),
    point,
    source: source,
    progress: meters,
  );
}
