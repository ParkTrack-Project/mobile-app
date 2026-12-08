import 'yandex_web_route_models.dart';

class YandexWebRouteCancellation {
  void cancel() {}
}

Future<YandexRoute?> requestYandexWebRoute({
  required double fromLatitude,
  required double fromLongitude,
  required double toLatitude,
  required double toLongitude,
  double? heading,
  YandexWebRouteCancellation? cancellation,
}) async => null;

Future<List<YandexRoute>> requestYandexWebRoutes({
  required double fromLatitude,
  required double fromLongitude,
  required double toLatitude,
  required double toLongitude,
  double? heading,
  YandexWebRouteCancellation? cancellation,
}) async => const [];
