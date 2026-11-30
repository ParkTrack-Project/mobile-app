import 'package:yandex_mapkit/yandex_mapkit.dart';
import '../utils/nav_math.dart';

class YandexRoute {
  const YandexRoute({
    required this.points,
    required this.durationSeconds,
    required this.distanceMeters,
    this.traffic = const [],
  });

  final List<Point> points;
  final double durationSeconds;
  final double distanceMeters;
  final List<RouteTraffic> traffic;

  factory YandexRoute.fromMapKit(DrivingRoute route) => YandexRoute(
    points: route.geometry,
    durationSeconds: route.metadata.weight.timeWithTraffic.value ?? 0,
    distanceMeters: route.metadata.weight.distance.value ?? 0,
    traffic: [
      for (final type in route.jamTypes)
        switch (type) {
          'FREE' => RouteTraffic.free,
          'LIGHT' => RouteTraffic.slow,
          'HARD' || 'VERY_HARD' || 'BLOCKED' => RouteTraffic.heavy,
          _ => RouteTraffic.unknown,
        },
    ],
  );
}
