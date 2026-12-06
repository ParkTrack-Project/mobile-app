import 'dart:convert';
import 'dart:js_interop';

import 'package:web/web.dart' as web;
import 'package:yandex_mapkit/yandex_mapkit.dart';

import 'yandex_web_route_models.dart';

@JS('parkTrackYandexMaps.route')
external JSPromise<JSString> _requestRoute(
  JSNumber fromLatitude,
  JSNumber fromLongitude,
  JSNumber toLatitude,
  JSNumber toLongitude,
  web.AbortSignal? signal,
);

class YandexWebRouteCancellation {
  final _controller = web.AbortController();

  void cancel() => _controller.abort();
}

Future<YandexRoute?> requestYandexWebRoute({
  required double fromLatitude,
  required double fromLongitude,
  required double toLatitude,
  required double toLongitude,
  YandexWebRouteCancellation? cancellation,
}) async {
  final response = await _requestRoute(
    fromLatitude.toJS,
    fromLongitude.toJS,
    toLatitude.toJS,
    toLongitude.toJS,
    cancellation?._controller.signal,
  ).toDart;
  final value = jsonDecode(response.toDart) as Map<String, dynamic>;
  final rawPoints = value['points'] as List<dynamic>? ?? const [];
  final points = rawPoints
      .map((rawPoint) {
        final point = rawPoint as List<dynamic>;
        return Point(
          latitude: (point[0] as num).toDouble(),
          longitude: (point[1] as num).toDouble(),
        );
      })
      .toList(growable: false);
  if (points.length < 2) return null;
  final firstUTurnIndex = value['firstUTurnIndex'];
  return YandexRoute(
    points: points,
    durationSeconds: (value['duration'] as num?)?.toDouble() ?? 0,
    distanceMeters: (value['distance'] as num?)?.toDouble() ?? 0,
    maneuverPositions: [
      for (final position
          in (value['maneuverPositions'] as List? ?? const []).whereType<num>())
        position.toDouble(),
    ],
    firstUTurnIndex:
        firstUTurnIndex is int &&
            firstUTurnIndex > 0 &&
            firstUTurnIndex < points.length - 1
        ? firstUTurnIndex
        : null,
  );
}
