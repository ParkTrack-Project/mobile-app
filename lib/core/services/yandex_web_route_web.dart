import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';

import 'package:web/web.dart' as web;
import 'package:yandex_mapkit/yandex_mapkit.dart';

import '../utils/nav_math.dart';
import '../utils/maneuver_signal.dart';
import '../network/api_exception.dart';
import 'yandex_web_route_models.dart';
import '../utils/navigation_lanes.dart';

@JS('parkTrackYandexMaps.route')
external JSPromise<JSString> _requestRoute(
  JSNumber fromLatitude,
  JSNumber fromLongitude,
  JSNumber toLatitude,
  JSNumber toLongitude,
  web.AbortSignal? signal,
  JSBoolean multiple,
  JSNumber? heading,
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
  double? heading,
  YandexWebRouteCancellation? cancellation,
}) async => (await _requestWebRoutes(
  fromLatitude: fromLatitude,
  fromLongitude: fromLongitude,
  toLatitude: toLatitude,
  toLongitude: toLongitude,
  heading: heading,
  cancellation: cancellation,
  multiple: false,
)).firstOrNull;

Future<List<YandexRoute>> requestYandexWebRoutes({
  required double fromLatitude,
  required double fromLongitude,
  required double toLatitude,
  required double toLongitude,
  double? heading,
  YandexWebRouteCancellation? cancellation,
}) => _requestWebRoutes(
  fromLatitude: fromLatitude,
  fromLongitude: fromLongitude,
  toLatitude: toLatitude,
  toLongitude: toLongitude,
  heading: heading,
  cancellation: cancellation,
  multiple: true,
);

Future<List<YandexRoute>> _requestWebRoutes({
  required double fromLatitude,
  required double fromLongitude,
  required double toLatitude,
  required double toLongitude,
  required bool multiple,
  double? heading,
  YandexWebRouteCancellation? cancellation,
}) async {
  final response = await _requestRoute(
    fromLatitude.toJS,
    fromLongitude.toJS,
    toLatitude.toJS,
    toLongitude.toJS,
    cancellation?._controller.signal,
    multiple.toJS,
    heading?.toJS,
  ).toDart;
  final value = jsonDecode(response.toDart) as Map<String, dynamic>;
  if (value['error'] case final String error) {
    if (error.contains('_NoSegment') || error.contains('_NoRoute')) {
      throw const AppFailure(AppFailureKind.routeNoRoad);
    }
    if (error == 'routing_timeout') {
      throw TimeoutException('Browser routing timed out');
    }
    if (error == 'routing_network') {
      throw const AppFailure(AppFailureKind.network);
    }
    if (error.startsWith('invalid_') ||
        error.endsWith('_invalid_json') ||
        error == 'osrm_invalid_geometry') {
      throw const FormatException('Invalid web routing data');
    }
    final status = RegExp(r'^osrm_http_(\d{3})_').firstMatch(error)?.group(1);
    throw AppFailure(
      AppFailureKind.routeLoad,
      statusCode: status == null ? null : int.parse(status),
    );
  }
  if (cancellation?._controller.signal.aborted == true) return const [];
  final origin = Point(latitude: fromLatitude, longitude: fromLongitude);
  final options = value['routes'] as List? ?? [value];
  return [
    for (final option in options.cast<Map<String, dynamic>>())
      _decodeRoute(option, origin),
  ];
}

YandexRoute _decodeRoute(Map<String, dynamic> value, Point origin) {
  final rawPoints = value['points'] as List<dynamic>? ?? const [];
  final points = rawPoints.map(_point).toList(growable: false);
  if (points.length < 2 ||
      points.any((point) => point == null) ||
      points.every((point) => point == points.first)) {
    throw const FormatException('Web router returned invalid driving geometry');
  }
  final geometry = points.cast<Point>();
  final roadStart = _point(value['roadStart']);
  final maneuvers = value['maneuverPositions'];
  final firstUTurnIndex = value['firstUTurnIndex'];
  final outgoingStreetNames = <double, String>{};
  for (final item in (value['outgoingStreetNames'] as List? ?? const [])) {
    if (item case [final num position, final String name]) {
      outgoingStreetNames[position.toDouble()] = name;
    }
  }
  return YandexRoute(
    points: geometry,
    requestedOrigin:
        roadStart != null && navDistanceM(roadStart, geometry.first) <= 5
        ? origin
        : null,
    durationSeconds: _nonNegative(value['duration']),
    distanceMeters: _nonNegative(value['distance']),
    hasTolls: value['hasTolls'] == true,
    signalTopology: parseSignalTopology(value['signalTopology']),
    maneuverPositions: maneuvers is List
        ? [
            for (final position in maneuvers.whereType<num>())
              if (position.isFinite &&
                  position > 0 &&
                  position < points.length - 1)
                position.toDouble(),
          ]
        : const [],
    outgoingStreetNames: Map.unmodifiable(outgoingStreetNames),
    routeLaneSigns: parseLaneSigns(
      value['routeLaneSigns'] as List? ?? const [],
    ),
    firstUTurnIndex:
        firstUTurnIndex is int &&
            firstUTurnIndex > 0 &&
            firstUTurnIndex < points.length - 1
        ? firstUTurnIndex
        : null,
  );
}

Point? _point(Object? coordinate) {
  if (coordinate is! List || coordinate.length < 2) return null;
  final latitude = coordinate[0];
  final longitude = coordinate[1];
  if (latitude is! num ||
      !latitude.isFinite ||
      latitude.abs() > 90 ||
      longitude is! num ||
      !longitude.isFinite ||
      longitude.abs() > 180) {
    return null;
  }
  return Point(latitude: latitude.toDouble(), longitude: longitude.toDouble());
}

double _nonNegative(Object? value) =>
    value is num && value.isFinite && value >= 0 ? value.toDouble() : 0;
