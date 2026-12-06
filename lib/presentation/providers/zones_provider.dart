import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../core/network/api_exception.dart';
import '../../domain/models/zone.dart';
import 'app_providers.dart';
import 'time_selector_provider.dart';
import 'filters_provider.dart';

const zoneAutoRefreshInterval = Duration(seconds: 20);

final rawZonesProvider =
    StateNotifierProvider<ZonesNotifier, AsyncValue<List<Zone>>>(
      (ref) => ZonesNotifier(ref),
    );

class ZonesNotifier extends StateNotifier<AsyncValue<List<Zone>>> {
  ZonesNotifier(this._ref) : super(const AsyncValue.loading()) {
    _refreshTimer = Timer.periodic(zoneAutoRefreshInterval, (_) => refresh());
  }

  final Ref _ref;
  Timer? _refreshTimer;
  String? _lastBbox;
  String? _lastRequestKey;
  CancelToken? _cancelToken;
  Future<void>? _pendingRequest;
  int _requestGeneration = 0;

  Future<void> fetchZones(String bbox, {bool force = false}) {
    final timeMode = _ref.read(timeSelectorProvider);
    final isActive = _ref.read(filtersProvider).hideInactive ? true : null;
    final requestKey = '$bbox|$timeMode|isActive=$isActive';
    if (requestKey == _lastRequestKey) {
      final pending = _pendingRequest;
      if (pending != null) return pending;
      if (!force && state.hasValue && !state.hasError) return Future.value();
    }

    _lastBbox = bbox;
    _lastRequestKey = requestKey;
    final request = Completer<void>();
    _pendingRequest = request.future;
    request.complete(
      _fetch(bbox, timeMode, isActive).whenComplete(() {
        if (identical(_pendingRequest, request.future)) _pendingRequest = null;
      }),
    );
    return request.future;
  }

  Future<void> _fetch(String bbox, TimeMode timeMode, bool? isActive) async {
    final generation = ++_requestGeneration;
    _cancelToken?.cancel('Superseded by a newer viewport request');
    final cancelToken = CancelToken();
    _cancelToken = cancelToken;
    state = const AsyncValue<List<Zone>>.loading().copyWithPrevious(state);
    try {
      final repo = _ref.read(zonesRepositoryProvider);
      final zones = await timeMode.when(
        now: () => repo.getZonesNow(
          bbox,
          isActive: isActive,
          cancelToken: cancelToken,
        ),
        past: (at) => repo.getZonesPast(
          bbox,
          at,
          isActive: isActive,
          cancelToken: cancelToken,
        ),
        future: (at) => repo.getZonesFuture(
          bbox,
          at,
          isActive: isActive,
          cancelToken: cancelToken,
        ),
      );
      if (generation != _requestGeneration || cancelToken.isCancelled) return;
      final previous = state.valueOrNull;
      state = AsyncValue.data(listEquals(previous, zones) ? previous! : zones);
    } catch (e, st) {
      if (generation != _requestGeneration) return;
      if (e is DioException && CancelToken.isCancel(e)) return;

      final failure = AppFailure.from(e);
      state = AsyncValue<List<Zone>>.error(failure, st).copyWithPrevious(state);
    } finally {
      if (identical(_cancelToken, cancelToken)) _cancelToken = null;
    }
  }

  Future<void> refresh() async {
    if (_lastBbox != null) await fetchZones(_lastBbox!, force: true);
  }

  void setForeground(bool foreground) {
    if (!foreground) {
      _refreshTimer?.cancel();
      _refreshTimer = null;
    } else if (_refreshTimer == null) {
      _refreshTimer = Timer.periodic(zoneAutoRefreshInterval, (_) => refresh());
      unawaited(refresh());
    }
  }

  void markAvailabilityPending() {
    _requestGeneration++;
    _cancelToken?.cancel('Parking time changed');
    _cancelToken = null;
    _pendingRequest = null;
    _lastRequestKey = null;
    final zones = state.valueOrNull;
    if (zones == null) {
      state = const AsyncValue.loading();
      return;
    }
    state = AsyncValue.data([
      for (final zone in zones)
        zone.copyWith(
          hasForecast: false,
          occupancyUpdatedAt: null,
          forecastFor: null,
          forecastGeneratedAt: null,
        ),
    ]);
  }

  void setErrorState(Object error, StackTrace stackTrace) {
    state = AsyncValue.error(error, stackTrace);
  }

  @override
  void dispose() {
    _refreshTimer?.cancel();
    _cancelToken?.cancel('Zones provider disposed');
    super.dispose();
  }
}

final filteredZonesProvider = Provider<List<Zone>>((ref) {
  final zones =
      ref.watch(rawZonesProvider.select((value) => value.valueOrNull)) ??
      const <Zone>[];
  final filters = ref.watch(filtersProvider);

  return zones.where((z) {
    if (filters.hideInactive && !z.isActive) return false;
    if (z.hasForecast) {
      if (filters.hideNoFreeSpots && z.freeCount == 0) return false;
      if (filters.minFreeCount > 0 && z.freeCount < filters.minFreeCount) {
        return false;
      }
    }
    if (z.confidence < filters.minConfidence) return false;
    if (filters.maxPayPerHour != null && z.pay > filters.maxPayPerHour!) {
      return false;
    }
    if (filters.hidePrivate && (z.isPrivate ?? false)) return false;
    if (filters.hideInaccessible && (z.isAccessible == false)) return false;
    if (z.locationType != null) {
      final typeKey = _locationTypeKey(z.locationType!);
      if (filters.hiddenLocationTypes.contains(typeKey)) return false;
    }
    return true;
  }).toList();
});

String _locationTypeKey(LocationType type) => switch (type) {
  LocationType.street => 'street',
  LocationType.yard => 'yard',
  LocationType.openLot => 'open_lot',
  LocationType.underground => 'underground',
  LocationType.multilevel => 'multilevel',
};
