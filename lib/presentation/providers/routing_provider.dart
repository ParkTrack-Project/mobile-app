import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:freezed_annotation/freezed_annotation.dart';
import 'package:yandex_mapkit/yandex_mapkit.dart';
import '../../core/network/api_exception.dart';
import '../../core/services/navigation_trace.dart';
import '../../domain/models/route_result.dart';
import '../screens/map/route_camera.dart';
import 'app_providers.dart';
import 'filters_provider.dart';
import 'parking_search_provider.dart';
import 'time_selector_provider.dart';

part 'routing_provider.freezed.dart';

@freezed
class RoutingState with _$RoutingState {
  const factory RoutingState.idle() = _Idle;
  const factory RoutingState.searching() = _Searching;
  const factory RoutingState.candidates(List<RouteCandidate> candidates) =
      _Candidates;
  const factory RoutingState.routePreview(ActiveRoute route) = _RoutePreview;
  const factory RoutingState.error(String message) = _Error;
}

@freezed
class Destination with _$Destination {
  const factory Destination({
    required double latitude,
    required double longitude,
    String? name,
    String? address,
  }) = _Destination;
}

final destinationProvider = StateProvider<Destination?>((ref) => null);

class SearchBias {
  const SearchBias({
    required this.latitude,
    required this.longitude,
    this.south,
    this.west,
    this.north,
    this.east,
  });

  final double latitude;
  final double longitude;
  final double? south;
  final double? west;
  final double? north;
  final double? east;
}

class RoutingFailureEvent {
  const RoutingFailureEvent({
    required this.id,
    required this.failure,
    required this.retry,
  });

  final int id;
  final AppFailure failure;
  final Future<void> Function() retry;
}

final routingFailureProvider = StateProvider<RoutingFailureEvent?>(
  (ref) => null,
);

final searchBiasProvider = StateProvider<SearchBias?>((ref) => null);

final searchQueryProvider = StateProvider<String>((ref) => '');

typedef RouteGeometry = ({
  List<Point> points,
  int distanceMeters,
  int durationSeconds,
});

const destinationRouteZoneId = 0;

class RoutingNotifier extends StateNotifier<RoutingState> {
  RoutingNotifier(this._ref) : super(const RoutingState.idle());

  final Ref _ref;
  CancelToken? _cancelToken;
  int _requestGeneration = 0;
  int _failureGeneration = 0;
  RoutingState? _stableState;

  static const _requestTimeout = Duration(seconds: 30);

  Future<T> _boundedRequest<T>(Future<T> request, CancelToken token) =>
      request.timeout(
        _requestTimeout,
        onTimeout: () {
          token.cancel('Routing request timed out');
          throw TimeoutException('Routing request timed out', _requestTimeout);
        },
      );

  void _startRequest({bool preserveStableState = true}) {
    _ref.read(routingFailureProvider.notifier).state = null;
    final stable = preserveStableState
        ? state.maybeWhen(
            candidates: (_) => state,
            routePreview: (_) => state,
            orElse: () => null,
          )
        : null;
    if (stable != null) {
      _stableState = stable;
    } else {
      state = const RoutingState.searching();
    }
  }

  void _publishFailure(
    Object error, {
    required AppFailureKind fallback,
    required Future<void> Function() retry,
  }) {
    final failure = AppFailure.from(error, fallback: fallback);
    NavigationTrace.sink?.call('route', {
      'operation': 'planning',
      'status': 'failed',
      'failure': failure.kind.name,
    }, false);
    final cached = _stableState;
    if (failure.isRecoverable && cached != null) {
      state = cached;
    } else {
      state = RoutingState.error(failure.kind.name);
    }
    _ref.read(routingFailureProvider.notifier).state = RoutingFailureEvent(
      id: ++_failureGeneration,
      failure: failure,
      retry: retry,
    );
  }

  Future<void> searchParking({
    required double originLat,
    required double originLon,
    Future<void> Function()? retry,
  }) async {
    final generation = ++_requestGeneration;
    _cancelToken?.cancel('Superseded by a newer routing request');
    final cancelToken = CancelToken();
    _cancelToken = cancelToken;
    _ref.read(parkingSearchProvider.notifier).startSearch();
    _stableState = null;
    _startRequest(preserveStableState: false);
    try {
      final destination = _ref.read(destinationProvider);
      final filters = _ref.read(filtersProvider);
      final useForecast = true;
      final candidates = await _boundedRequest(
        _ref
            .read(routingRepositoryProvider)
            .searchParking(
              originLat: originLat,
              originLon: originLon,
              destinationLat: destination?.latitude,
              destinationLon: destination?.longitude,
              maxPay: filters.maxPayPerHour,
              minConfidence: filters.minConfidence > 0
                  ? filters.minConfidence
                  : null,
              minFreeCount: filters.hideNoFreeSpots ? 1 : null,
              useForecast: useForecast,
              cancelToken: cancelToken,
            ),
        cancelToken,
      );
      if (generation != _requestGeneration || cancelToken.isCancelled) return;
      state = RoutingState.candidates(candidates);
      _stableState = state;
      _ref.read(parkingSearchProvider.notifier).showResults(candidates);
    } catch (e) {
      if (e is DioException && CancelToken.isCancel(e)) return;
      if (generation != _requestGeneration) return;
      _ref.read(parkingSearchProvider.notifier).showSearchError();
      _publishFailure(
        e,
        fallback: AppFailureKind.network,
        retry:
            retry ??
            () => searchParking(originLat: originLat, originLon: originLon),
      );
    }
  }

  Future<void> buildRoute({
    required double originLat,
    required double originLon,
    required int selectedZoneId,
    List<Point>? routePolyline,
    int? routeDistanceMeters,
    int? routeDurationSeconds,
    Future<RouteGeometry?> Function()? routeGeometryFallback,
    Future<void> Function()? retry,
  }) async {
    final generation = ++_requestGeneration;
    _cancelToken?.cancel('Superseded by a newer routing request');
    final cancelToken = CancelToken();
    _cancelToken = cancelToken;
    _startRequest();
    try {
      final destination = _ref.read(destinationProvider);
      final timeMode = _ref.read(timeSelectorProvider);
      final useForecast = timeMode.maybeWhen(
        future: (_) => true,
        orElse: () => null,
      );
      var route = await _boundedRequest(
        _ref
            .read(routingRepositoryProvider)
            .createRoute(
              originLat: originLat,
              originLon: originLon,
              destinationLat: destination?.latitude,
              destinationLon: destination?.longitude,
              selectedZoneId: selectedZoneId,
              useForecast: useForecast,
              cancelToken: cancelToken,
            ),
        cancelToken,
      );
      if (generation != _requestGeneration || cancelToken.isCancelled) return;
      RouteGeometry? fallbackGeometry;
      final primaryPolyline =
          _usablePolyline(routePolyline) ??
          _usablePolyline(route.routePolyline);
      if ((primaryPolyline == null || primaryPolyline.length < 2) &&
          routeGeometryFallback != null) {
        fallbackGeometry = await _boundedRequest(
          routeGeometryFallback(),
          cancelToken,
        );
        if (generation != _requestGeneration || cancelToken.isCancelled) {
          return;
        }
      }
      final resolvedPolyline =
          primaryPolyline ?? _usablePolyline(fallbackGeometry?.points);
      if (resolvedPolyline == null || resolvedPolyline.length < 2) {
        throw StateError('The routing services returned no driving route');
      }
      route = route.copyWith(
        routePolyline: resolvedPolyline,
        routeDistanceMeters:
            fallbackGeometry?.distanceMeters ??
            routeDistanceMeters ??
            route.routeDistanceMeters,
        routeDurationSeconds:
            fallbackGeometry?.durationSeconds ??
            routeDurationSeconds ??
            route.routeDurationSeconds,
      );
      state = RoutingState.routePreview(route);
      _stableState = state;
    } catch (e) {
      if (e is DioException && CancelToken.isCancel(e)) return;
      if (generation != _requestGeneration) return;
      _ref.read(parkingSearchProvider.notifier).backToResults();
      _publishFailure(
        e,
        fallback: AppFailureKind.routeLoad,
        retry:
            retry ??
            () => buildRoute(
              originLat: originLat,
              originLon: originLon,
              selectedZoneId: selectedZoneId,
              routePolyline: routePolyline,
              routeDistanceMeters: routeDistanceMeters,
              routeDurationSeconds: routeDurationSeconds,
              routeGeometryFallback: routeGeometryFallback,
            ),
      );
    }
  }

  List<Point>? _usablePolyline(List<Point>? points) {
    if (points == null || points.length < 2) return null;
    final valid = validRoutePoints(points);
    if (valid.length != points.length ||
        valid.every((point) => point == valid.first)) {
      return null;
    }
    return points;
  }

  void showDestinationRoutePreview(
    RouteGeometry geometry, {
    int zoneId = destinationRouteZoneId,
  }) {
    if (geometry.points.length < 2) {
      throw ArgumentError.value(
        geometry.points,
        'geometry.points',
        'A route preview requires at least two points',
      );
    }
    _requestGeneration++;
    _cancelToken?.cancel('Superseded by a destination route preview');
    _cancelToken = null;
    _ref.read(routingFailureProvider.notifier).state = null;
    _ref.read(parkingSearchProvider.notifier).clear();
    state = RoutingState.routePreview(
      ActiveRoute(
        routeId: 0,
        status: 'ready',
        selectedZoneId: zoneId,
        routePolyline: geometry.points,
        routeDistanceMeters: geometry.distanceMeters,
        routeDurationSeconds: geometry.durationSeconds,
        candidates: const [],
      ),
    );
    _stableState = state;
  }

  Future<void> loadRoute(int routeId) async {
    final generation = ++_requestGeneration;
    _cancelToken?.cancel('Superseded by a shared route request');
    _cancelToken = null;
    _stableState = null;
    _startRequest(preserveStableState: false);
    try {
      final route = await _ref
          .read(routingRepositoryProvider)
          .getRoute(routeId);
      if (generation != _requestGeneration) return;
      state = RoutingState.routePreview(route);
      _stableState = state;
    } catch (error) {
      if (generation != _requestGeneration) return;
      _publishFailure(
        error,
        fallback: AppFailureKind.routeLoad,
        retry: () => loadRoute(routeId),
      );
    }
  }

  void reset() {
    _requestGeneration++;
    _cancelToken?.cancel('Routing reset');
    _cancelToken = null;
    _stableState = null;
    _ref.read(routingFailureProvider.notifier).state = null;
    _ref.read(parkingSearchProvider.notifier).clear();
    state = const RoutingState.idle();
  }

  @override
  void dispose() {
    _cancelToken?.cancel('Routing provider disposed');
    super.dispose();
  }
}

final routingProvider = StateNotifierProvider<RoutingNotifier, RoutingState>(
  (ref) => RoutingNotifier(ref),
);
