import 'dart:async';
import 'dart:collection';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:geolocator/geolocator.dart';

import '../storage/location_storage.dart';
import 'browser_location.dart';
import 'navigation_trace.dart';

abstract final class LocationAccuracyPolicy {
  static const mapCenter = 300.0;
  static const parking = 300.0;
  static const routePreview = 300.0;
  static const navigationStart = 50.0;
  static const navigationPreferred = 25.0;
  static const acquisitionTimeout = Duration(seconds: 10);
  static const maximumFixAge = Duration(seconds: 15);

  static bool isValid(Position fix) =>
      fix.latitude.isFinite &&
      fix.longitude.isFinite &&
      fix.latitude.abs() <= 90 &&
      fix.longitude.abs() <= 180 &&
      fix.accuracy.isFinite &&
      fix.accuracy >= 0;

  static bool isRecent(Position fix, DateTime now) {
    final age = now.difference(fix.timestamp);
    return age <= maximumFixAge && age >= const Duration(seconds: -3);
  }
}

enum LocationReliability { normal, networkUnavailable, suspicious }

typedef LocationInput = ({String source, Position? position, bool? available});

class AndroidProviderPosition extends Position {
  AndroidProviderPosition(Map<dynamic, dynamic> data)
    : provider = data['provider'] as String,
      elapsedRealtimeNs = data['elapsed_realtime_ns'] as int?,
      super(
        longitude: (data['longitude'] as num).toDouble(),
        latitude: (data['latitude'] as num).toDouble(),
        timestamp: DateTime.fromMillisecondsSinceEpoch(
          data['timestamp'] as int,
        ),
        accuracy: (data['accuracy'] as num).toDouble(),
        altitude: (data['altitude'] as num).toDouble(),
        altitudeAccuracy: (data['altitude_accuracy'] as num).toDouble(),
        heading: (data['heading'] as num).toDouble(),
        headingAccuracy: (data['heading_accuracy'] as num).toDouble(),
        speed: (data['speed'] as num).toDouble(),
        speedAccuracy: (data['speed_accuracy'] as num).toDouble(),
        isMocked: data['is_mocked'] as bool,
      );

  final String provider;
  final int? elapsedRealtimeNs;
}

abstract interface class LocationPlatformClient {
  Future<bool> isLocationServiceEnabled();

  Future<LocationPermission> checkPermission();

  Future<LocationPermission> requestPermission();

  Future<Position?> getLastKnownPosition();

  Future<Position> getCurrentPosition({
    required LocationSettings locationSettings,
  });

  Stream<Position> getPositionStream({
    required LocationSettings locationSettings,
  });
}

class GeolocatorLocationPlatformClient implements LocationPlatformClient {
  const GeolocatorLocationPlatformClient();

  static final _androidGps =
      const EventChannel('com.parktrack.mobile/gps_location')
          .receiveBroadcastStream()
          .where((value) => value is Map && value.containsKey('latitude'))
          .map((value) => AndroidProviderPosition(value as Map));

  @override
  Future<bool> isLocationServiceEnabled() =>
      Geolocator.isLocationServiceEnabled();

  @override
  Future<LocationPermission> checkPermission() => Geolocator.checkPermission();

  @override
  Future<LocationPermission> requestPermission() =>
      Geolocator.requestPermission();

  @override
  Future<Position?> getLastKnownPosition() => Geolocator.getLastKnownPosition();

  @override
  Future<Position> getCurrentPosition({
    required LocationSettings locationSettings,
  }) => Geolocator.getCurrentPosition(locationSettings: locationSettings);

  @override
  Stream<Position> getPositionStream({
    required LocationSettings locationSettings,
  }) => kIsWeb
      ? watchBrowserLocation()
      : defaultTargetPlatform == TargetPlatform.android
      ? _androidGps
      : Geolocator.getPositionStream(locationSettings: locationSettings);
}

abstract interface class NetworkPositionSource {
  Future<Position?> getCurrentPosition();

  Stream<NetworkPositionUpdate> watchPositions();
}

class NetworkPositionUpdate {
  const NetworkPositionUpdate({required this.providerAvailable, this.position});

  final bool providerAvailable;
  final Position? position;
}

class AndroidNetworkPositionSource implements NetworkPositionSource {
  const AndroidNetworkPositionSource();

  static const _methodChannel = MethodChannel('com.parktrack.mobile/location');
  static const _eventChannel = EventChannel(
    'com.parktrack.mobile/network_location',
  );
  static final Stream<NetworkPositionUpdate> _positionStream = _eventChannel
      .receiveBroadcastStream()
      .map(_decodeUpdate);

  static NetworkPositionUpdate _decodeUpdate(Object? value) {
    if (value is! Map) {
      throw const FormatException('Invalid Android network location event');
    }
    final providerAvailable = value['provider_available'] as bool? ?? true;
    final position =
        value['provider'] == 'network' && value.containsKey('latitude')
        ? AndroidProviderPosition(value)
        : null;
    return NetworkPositionUpdate(
      providerAvailable: providerAvailable,
      position: position,
    );
  }

  @override
  Future<Position?> getCurrentPosition() async {
    try {
      final value = await _methodChannel.invokeMethod<Object?>(
        'getNetworkPosition',
      );
      if (value == null) return null;
      if (value is! Map || value['provider'] != 'network') return null;
      return AndroidProviderPosition(value);
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    } on ArgumentError {
      return null;
    }
  }

  @override
  Stream<NetworkPositionUpdate> watchPositions() => _positionStream;
}

class PreferredLocationService {
  PreferredLocationService({
    LocationPlatformClient platform = const GeolocatorLocationPlatformClient(),
    NetworkPositionSource networkSource = const AndroidNetworkPositionSource(),
    LocationPositionStorage? storage,
    LocationPositionStorage? networkStorage,
    bool? preferAndroidNetwork,
    Stream<LocationInput>? locationInput,
    DateTime Function()? clock,
    Position? initialAcceptedPosition,
    String? initialAcceptedSource,
    this.networkFallbackDelay = const Duration(seconds: 5),
    this.networkTimeout = const Duration(seconds: 5),
    this.fallbackTimeout = const Duration(seconds: 5),
    this.acquisitionTimeout = LocationAccuracyPolicy.acquisitionTimeout,
  }) : _platform = platform,
       _locationInput = locationInput,
       _clock = clock ?? DateTime.now,
       _networkSource = networkSource,
       _storage = storage ?? LocationStorage(),
       _networkStorage =
           networkStorage ??
           LocationStorage(
             key: LocationStorage.lastSuccessfulNetworkLocationKey,
           ),
       _preferAndroidNetwork =
           preferAndroidNetwork ??
           (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
    if (initialAcceptedPosition != null) {
      _accepted = initialAcceptedPosition;
      _sources[initialAcceptedPosition] =
          initialAcceptedSource ?? 'initial-reference';
    }
  }

  static const networkPriorityWindow = Duration(milliseconds: 850);
  static const _networkEvidenceAge = Duration(milliseconds: 2500);
  static const _networkComparisonWindow = Duration(milliseconds: 1500);
  static const _logPrefix = '[ParkTrackLocation]';

  final LocationPlatformClient _platform;
  final Stream<LocationInput>? _locationInput;
  final DateTime Function() _clock;
  final NetworkPositionSource _networkSource;
  final LocationPositionStorage _storage;
  final LocationPositionStorage _networkStorage;
  final bool _preferAndroidNetwork;
  final Duration networkFallbackDelay;
  final Duration networkTimeout;
  final Duration fallbackTimeout;
  final Duration acquisitionTimeout;
  final _acquisitions = <double, Future<Position>>{};
  Stream<Position>? _sharedPositions;
  Future<void>? _positionStreamStop;
  Future<void>? _locationAccess;
  Position? _accepted;
  Position? _lastNetwork;
  Position? _conflictingNetwork;
  final _fallbackHistory = Queue<Position>();
  final _sources = Expando<String>();
  final _lastMeasuredBySource = <String, DateTime>{};
  Position? _recoveryCandidate;
  DateTime? _recoveryStartedAt;
  int _recoveryCount = 0;
  bool _recoveryHasIndependentNetwork = false;
  int _recoveryRevision = 0;
  DateTime? _lastPersisted;
  DateTime? _lastNetworkPersisted;
  bool? _networkProviderAvailable;
  final _reliability = ValueNotifier(LocationReliability.normal);

  ValueListenable<LocationReliability> get reliability => _reliability;
  bool? get networkProviderAvailable => _networkProviderAvailable;
  int get recoveryRevision => _recoveryRevision;

  String get acceptedSource =>
      _accepted == null ? 'none' : sourceOf(_accepted!);

  String sourceOf(Position fix) =>
      _sources[fix] ?? (kIsWeb ? 'browser' : 'platform-provider-unexposed');

  Position? get recentAcceptedPosition {
    final fix = _accepted;
    return fix != null && LocationAccuracyPolicy.isRecent(fix, _clock())
        ? fix
        : null;
  }

  bool isAccepted(Position position) => identical(_accepted, position);

  Map<String, Object?> diagnosticState() {
    final accepted = _accepted;
    Map<String, Object?> describe(Position? position) => position == null
        ? <String, Object?>{}
        : {
            'source': sourceOf(position),
            'timestampMs': position.timestamp.millisecondsSinceEpoch,
            'latitude': position.latitude,
            'longitude': position.longitude,
            'accuracy': position.accuracy,
            'speed': position.speed,
            'heading': position.heading,
            'reliability': _reliability.value.name,
          };
    return {
      'accepted': describe(accepted),
      'network': describe(_lastNetwork),
      'lastMeasuredBySource': {
        for (final entry in _lastMeasuredBySource.entries)
          entry.key: entry.value.millisecondsSinceEpoch,
      },
      'fallbackHistory': [
        for (final position in _fallbackHistory) describe(position),
      ],
      'providerAvailable': _networkProviderAvailable,
      'recovery': {
        'revision': _recoveryRevision,
        'candidate': describe(_recoveryCandidate),
        'candidateCount': _recoveryCount,
        'startedAtMs': _recoveryStartedAt?.millisecondsSinceEpoch,
        'hasIndependentNetwork': _recoveryHasIndependentNetwork,
      },
      'arbitration': {
        'preferAndroidNetwork': _preferAndroidNetwork,
        'networkPriorityMs': networkPriorityWindow.inMilliseconds,
        'networkEvidenceAgeMs': _networkEvidenceAge.inMilliseconds,
        'networkComparisonWindowMs': _networkComparisonWindow.inMilliseconds,
      },
    };
  }

  Future<Position> acquirePosition({
    required double maximumAccuracy,
    Position? current,
  }) => _acquisitions[maximumAccuracy] ??= _acquirePosition().whenComplete(() {
    _acquisitions.remove(maximumAccuracy);
  });

  Future<Position> _acquirePosition() async {
    final result = Completer<Position>();
    StreamSubscription<Position>? positions;

    void consider(Position? fix) {
      if (result.isCompleted ||
          !_isValid(fix) ||
          !LocationAccuracyPolicy.isRecent(fix!, _clock()) ||
          (_preferAndroidNetwork && fix.isMocked)) {
        return;
      }
      result.complete(fix);
    }

    final timeout = Timer(acquisitionTimeout, () {
      if (result.isCompleted) return;
      result.completeError(
        const PositionUpdateException('No recent trusted position'),
      );
    });

    Future<void> start() async {
      try {
        if (_locationInput == null) await _ensureLocationAccess();
        if (result.isCompleted) return;
        consider(_accepted);
        if (result.isCompleted) return;
        positions = watchCurrentPosition().listen(
          consider,
          onError: (Object error, StackTrace stack) {
            if (!result.isCompleted &&
                (error is PermissionDeniedException ||
                    error is LocationServiceDisabledException)) {
              result.completeError(error, stack);
            }
          },
        );
      } catch (error, stack) {
        if (!result.isCompleted) result.completeError(error, stack);
      }
    }

    unawaited(start());
    try {
      return await result.future;
    } finally {
      timeout.cancel();
      // Platform cancellation may itself await an outstanding location call.
      unawaited(positions?.cancel());
    }
  }

  Future<Position> getCurrentPosition() async {
    if (_locationInput != null) {
      return acquirePosition(maximumAccuracy: LocationAccuracyPolicy.mapCenter);
    }
    await _ensureLocationAccess();

    if (_preferAndroidNetwork) {
      _debugLog('current source=android-network-first');
      return _getCurrentAndroidPosition();
    }

    Object? freshError;
    try {
      final fresh = await _platform.getCurrentPosition(
        locationSettings: LocationSettings(
          accuracy: LocationAccuracy.medium,
          timeLimit: fallbackTimeout,
        ),
      );
      if (_accept(fresh, network: false)) {
        _debugLog('current source=fused result=${_describe(fresh)}');
        await _remember(fresh);
        return fresh;
      }
    } catch (error) {
      freshError = error;
    }
    final cached = await getLastKnownPosition();
    if (cached != null) {
      _debugLog('current source=cache result=${_describe(cached)}');
      return cached;
    }
    if (freshError != null) throw freshError;
    throw const PositionUpdateException('No valid location is available');
  }

  Future<Position> _getCurrentAndroidPosition() async {
    final wait = Stopwatch()..start();
    final networkPosition = await _networkPosition();
    if (_isFreshAndroidFix(networkPosition) &&
        _accept(networkPosition!, network: true)) {
      _debugLog('current source=network result=${_describe(networkPosition)}');
      await _rememberNetwork(networkPosition);
      return networkPosition;
    }
    _debugLog('current source=network rejected=${_describe(networkPosition)}');

    final remainingGrace = networkFallbackDelay - wait.elapsed;
    if (remainingGrace > Duration.zero) {
      _debugLog(
        'current fallback=waiting remainingMs=${remainingGrace.inMilliseconds}',
      );
      await Future<void>.delayed(remainingGrace);
    }

    Object? freshError;
    try {
      final fresh = await _platform.getCurrentPosition(
        locationSettings: LocationSettings(timeLimit: fallbackTimeout),
      );
      if (_isFreshAndroidFix(fresh) && _accept(fresh, network: false)) {
        _debugLog('current source=fused result=${_describe(fresh)}');
        await _remember(fresh);
        return fresh;
      }
    } catch (error) {
      freshError = error;
    }

    final cached = await _getAndroidFallbackPosition();
    if (cached != null) {
      _debugLog('current source=fallback-cache result=${_describe(cached)}');
      return cached;
    }
    if (freshError != null) throw freshError;
    throw const PositionUpdateException('No valid location is available');
  }

  Future<Position?> getLastKnownPosition() async {
    if (_locationInput != null) return _accepted;
    if (_preferAndroidNetwork) {
      try {
        final trustedNetwork = await _networkStorage.read();
        final result = _isTrustedAndroidPosition(trustedNetwork)
            ? trustedNetwork
            : null;
        _debugLog('lastKnown source=network-cache result=${_describe(result)}');
        return result;
      } catch (_) {
        _debugLog('lastKnown source=network-cache error=true');
        return null;
      }
    }

    try {
      final cached = await _platform.getLastKnownPosition();
      if (_isValid(cached)) return cached;
    } catch (_) {
      // Some browsers and devices do not expose a last-known position.
    }
    try {
      final stored = await _storage.read();
      return _isValid(stored) ? stored : null;
    } catch (_) {
      return null;
    }
  }

  /// Both map modes use the same platform subscription while either is active.
  Stream<Position> watchCurrentPosition() => _sharedPositions ??=
      _watchCurrentPosition(_positionStreamStop).asBroadcastStream(
        onCancel: (subscription) {
          _sharedPositions = null;
          _positionStreamStop = subscription.cancel();
        },
      );

  Stream<Position> _watchCurrentPosition(Future<void>? previousStop) async* {
    await previousStop;
    final input = _locationInput;
    if (input != null) {
      await for (final event in input) {
        final network = event.source == 'android-network';
        final available = event.available;
        if (network && available != null) _setNetworkAvailability(available);
        final position = event.position;
        if (position != null &&
            _accept(position, network: network, recordedSource: event.source)) {
          yield position;
        }
      }
      return;
    }
    await _ensureLocationAccess();
    final settings = _preferAndroidNetwork
        ? AndroidSettings(
            accuracy: LocationAccuracy.high,
            intervalDuration: const Duration(milliseconds: 400),
          )
        : const LocationSettings(accuracy: LocationAccuracy.medium);

    if (_preferAndroidNetwork) {
      _debugLog('watch source=android-network-first');
      yield* _watchAndroidPositions(settings);
      return;
    }

    yield* _platform
        .getPositionStream(locationSettings: settings)
        .where((position) => _accept(position, network: false))
        .map((position) {
          _persistLive(position);
          return position;
        });
  }

  void _setNetworkAvailability(bool available) {
    if (!available) {
      _lastNetwork = null;
      _conflictingNetwork = null;
    }
    if (_networkProviderAvailable == available) return;
    _networkProviderAvailable = available;
    NavigationTrace.sink?.call('provider', {
      'source': 'android-network',
      'available': available,
    }, false);
  }

  Stream<Position> _watchAndroidPositions(LocationSettings fallbackSettings) {
    late final StreamController<Position> controller;
    StreamSubscription<NetworkPositionUpdate>? networkSubscription;
    StreamSubscription<Position>? fallbackSubscription;

    void onNetworkUpdate(NetworkPositionUpdate update) {
      _setNetworkAvailability(update.providerAvailable);
      final position = update.position;
      if (position != null && _accept(position, network: true)) {
        _persistLive(position, network: true);
        controller.add(position);
      }
    }

    Future<void> cancelAll() async {
      await Future.wait([
        if (networkSubscription != null) networkSubscription!.cancel(),
        if (fallbackSubscription != null) fallbackSubscription!.cancel(),
      ]);
    }

    void start() {
      _networkProviderAvailable = null;
      networkSubscription = _networkSource.watchPositions().listen(
        onNetworkUpdate,
        onError: (Object _) => onNetworkUpdate(
          const NetworkPositionUpdate(providerAvailable: false),
        ),
      );
      final seen = <String>{};
      fallbackSubscription = _platform
          .getPositionStream(locationSettings: fallbackSettings)
          .listen(
            (position) {
              if (position is AndroidProviderPosition &&
                  seen.add(position.provider)) {
                NavigationTrace.sink?.call('provider', {
                  'source': 'android-${position.provider}',
                  'available': true,
                }, false);
              }
              if (_accept(position, network: false, gps: true)) {
                _persistLive(position);
                controller.add(position);
              }
            },
            onError: (Object error, StackTrace stack) {
              if (error is PlatformException &&
                  error.code == 'PERMISSION_DENIED') {
                controller.addError(
                  const PermissionDeniedException(null),
                  stack,
                );
              }
            },
          );
    }

    controller = StreamController<Position>(
      onListen: start,
      onCancel: cancelAll,
    );
    return controller.stream;
  }

  Future<void> _ensureLocationAccess() =>
      _locationAccess ??= _requestLocationAccess()
          .timeout(acquisitionTimeout)
          .whenComplete(() => _locationAccess = null);

  Future<void> _requestLocationAccess() async {
    final serviceEnabled = await _platform.isLocationServiceEnabled();
    NavigationTrace.sink?.call('location_settings', {
      'enabled': serviceEnabled,
    }, false);
    _debugLog('access serviceEnabled=$serviceEnabled');
    if (!serviceEnabled) {
      throw const LocationServiceDisabledException();
    }

    var permission = await _platform.checkPermission();
    _debugLog('access permission=$permission');
    if (permission == LocationPermission.denied) {
      permission = await _platform.requestPermission();
      _debugLog('access requestedPermission=$permission');
    }
    NavigationTrace.sink?.call('location_permission', {
      'permission': permission.name,
    }, false);
    if (permission == LocationPermission.denied ||
        permission == LocationPermission.deniedForever) {
      throw const PermissionDeniedException(null);
    }
  }

  Future<Position?> _networkPosition() async {
    try {
      return await _networkSource.getCurrentPosition().timeout(
        networkTimeout,
        onTimeout: () {
          _debugLog(
            'network oneShot timeoutMs=${networkTimeout.inMilliseconds}',
          );
          return null;
        },
      );
    } catch (error) {
      _debugLog('network oneShot error=$error');
      return null;
    }
  }

  Future<Position?> _getAndroidFallbackPosition() async {
    try {
      final networkCached = await _networkStorage.read();
      if (_isTrustedAndroidPosition(networkCached)) return networkCached;
    } catch (_) {
      // Continue with the explicitly allowed GPS fallback caches.
    }
    try {
      final systemCached = await _platform.getLastKnownPosition();
      if (_isTrustedAndroidPosition(systemCached)) return systemCached;
    } catch (_) {
      // Some devices do not expose a last-known position.
    }
    try {
      final stored = await _storage.read();
      return _isTrustedAndroidPosition(stored) ? stored : null;
    } catch (_) {
      return null;
    }
  }

  bool _isValid(Position? position) {
    return position != null && LocationAccuracyPolicy.isValid(position);
  }

  bool _isTrustedAndroidPosition(Position? position) =>
      _isValid(position) && !position!.isMocked;

  bool _isFreshAndroidFix(Position? position) =>
      _isTrustedAndroidPosition(position) &&
      LocationAccuracyPolicy.isRecent(position!, DateTime.now());

  bool _accept(
    Position position, {
    required bool network,
    bool gps = false,
    String? recordedSource,
  }) {
    final now = _clock();
    final trace = NavigationTrace.sink;
    final source =
        recordedSource ??
        (position is AndroidProviderPosition
            ? 'android-${position.provider}'
            : network
            ? 'android-network'
            : gps
            ? 'android-gps'
            : kIsWeb
            ? 'browser'
            : 'platform-provider-unexposed');
    trace?.call('raw_location', {
      'source': source,
      'measurementMs': position.timestamp.millisecondsSinceEpoch,
      'receivedMs': now.millisecondsSinceEpoch,
      'ageMs': now.difference(position.timestamp).inMilliseconds,
      'latitude': position.latitude,
      'longitude': position.longitude,
      'accuracy': position.accuracy,
      'speed': position.speed,
      'speedValid': position.speed.isFinite && position.speed >= 0,
      'speedAccuracy': position.speedAccuracy,
      'heading': position.heading,
      'headingAccuracy': position.headingAccuracy,
      'altitude': position.altitude,
      'altitudeAccuracy': position.altitudeAccuracy,
      'mocked': position.isMocked,
      'elapsedRealtimeNs': position is AndroidProviderPosition
          ? position.elapsedRealtimeNs
          : null,
    }, false);
    bool decide(String reason, {bool accepted = false}) {
      trace?.call('location_decision', {
        'source': source,
        'measurementMs': position.timestamp.millisecondsSinceEpoch,
        'accepted': accepted,
        'reason': reason,
        'reliability': _reliability.value.name,
        'ageMs': now.difference(position.timestamp).inMilliseconds,
        'accuracy': position.accuracy,
        'freshnessLimitMs':
            (network && _preferAndroidNetwork
                    ? _networkEvidenceAge
                    : LocationAccuracyPolicy.maximumFixAge)
                .inMilliseconds,
        if (network)
          'comparisonWindowMs': _networkComparisonWindow.inMilliseconds,
      }, false);
      return accepted;
    }

    if (!_isValid(position)) return decide('invalid_coordinates_or_accuracy');
    if (!LocationAccuracyPolicy.isRecent(position, now)) {
      return decide('measurement_outside_freshness_window');
    }
    if (_preferAndroidNetwork && position.isMocked) {
      return decide('mock_location');
    }
    final measured = _lastMeasuredBySource[source];
    if (measured != null && !position.timestamp.isAfter(measured)) {
      return decide('duplicate_or_out_of_order');
    }
    _lastMeasuredBySource[source] = position.timestamp;
    final previous = _accepted;
    final advances =
        previous == null || position.timestamp.isAfter(previous.timestamp);
    final age = now.difference(position.timestamp);
    var networkCorroborated = false;
    var recoveredReference = false;

    bool recoverableDisplacement() {
      if (previous == null || !advances || _plausible(previous, position)) {
        return false;
      }
      final candidate = _recoveryCandidate;
      final closeToCandidate =
          candidate != null &&
          now.difference(_recoveryStartedAt ?? now) <=
              const Duration(seconds: 8) &&
          _consistentRecoveryCandidate(candidate, position);
      if (closeToCandidate) {
        _recoveryCount++;
      } else {
        _recoveryCandidate = position;
        _recoveryStartedAt = now;
        _recoveryCount = 1;
        _recoveryHasIndependentNetwork = false;
      }
      if (network) _recoveryHasIndependentNetwork = true;
      final required = _recoveryHasIndependentNetwork ? 2 : 3;
      trace?.call('location_recovery', {
        'source': source,
        'candidateCount': _recoveryCount,
        'requiredCount': required,
        'hasIndependentNetwork': _recoveryHasIndependentNetwork,
        'durationMs': _recoveryStartedAt == null
            ? 0
            : now.difference(_recoveryStartedAt!).inMilliseconds,
        'reason': closeToCandidate
            ? 'consistent_candidate_repeated'
            : 'candidate_started',
      }, false);
      return _recoveryCount >= required;
    }

    if (_preferAndroidNetwork && network) {
      if (_networkProviderAvailable == false) {
        return decide('network_provider_unavailable');
      }
      if (age > _networkEvidenceAge) return decide('network_measurement_stale');
      final precise =
          position.accuracy <= LocationAccuracyPolicy.navigationPreferred;
      if (!precise &&
          previous != null &&
          now.difference(previous.timestamp) <= _networkEvidenceAge &&
          previous.accuracy < position.accuracy) {
        return decide('network_accuracy_insufficient');
      }
      final aligned = _nearestFallback(position.timestamp);
      if (aligned != null && !_consistentWithNetwork(position, aligned)) {
        final conflict = _conflictingNetwork;
        networkCorroborated =
            precise &&
            conflict != null &&
            position.timestamp.difference(conflict.timestamp) <=
                const Duration(seconds: 9) &&
            _consistentWithNetwork(conflict, position);
        _conflictingNetwork = precise ? position : null;
        if (!networkCorroborated && !recoverableDisplacement()) {
          return decide('network_conflict_unconfirmed');
        }
        recoveredReference = !networkCorroborated;
        _reliability.value = LocationReliability.suspicious;
      } else {
        _conflictingNetwork = null;
      }
      if (!advances) {
        if (precise &&
            (aligned != null || _consistentWithNetwork(position, previous))) {
          _lastNetwork = position;
        }
        return decide(
          networkCorroborated
              ? 'delayed_network_conflict_corroborated'
              : 'delayed_network_evidence',
        );
      }
    }

    final trusted = _lastNetwork;
    if (!network && _preferAndroidNetwork) {
      if (trusted != null &&
          (position.timestamp.difference(trusted.timestamp)).abs() <=
              _networkEvidenceAge &&
          !_consistentWithNetwork(trusted, position)) {
        _reliability.value = LocationReliability.suspicious;
        return decide('contradicted_by_network');
      }
      // Fused and GPS can be derived from the same observation. This history
      // is one fallback stream for comparison with independent network data.
      while (_fallbackHistory.isNotEmpty &&
          (_fallbackHistory.length >= 24 ||
              now.difference(_fallbackHistory.first.timestamp) >
                  const Duration(seconds: 5))) {
        _fallbackHistory.removeFirst();
      }
      if (position.accuracy <= LocationAccuracyPolicy.navigationStart &&
          age <= _networkEvidenceAge) {
        _fallbackHistory.add(position);
      }
    }
    if (!advances) return decide('older_than_accepted');
    if (previous != null &&
        !networkCorroborated &&
        !_plausible(previous, position) &&
        !recoveredReference) {
      recoveredReference = recoverableDisplacement();
      if (!recoveredReference) {
        if (!network) _reliability.value = LocationReliability.suspicious;
        _debugLog('rejected source=${network ? 'network' : 'platform'} jump');
        return decide('implausible_displacement');
      }
    }
    if (previous != null &&
        !LocationAccuracyPolicy.isRecent(previous, now) &&
        !_plausible(previous, position)) {
      recoveredReference = true;
    }
    if (!network &&
        trusted != null &&
        _networkProviderAvailable != false &&
        identical(previous, trusted) &&
        now.difference(trusted.timestamp) < networkPriorityWindow) {
      return decide('preferred_network_fix');
    }
    if (network) _lastNetwork = position;
    _accepted = position;
    _sources[position] = source;
    if (recoveredReference) {
      _recoveryCandidate = null;
      _recoveryStartedAt = null;
      _recoveryCount = 0;
      _recoveryHasIndependentNetwork = false;
      _recoveryRevision++;
    } else {
      _recoveryCandidate = null;
      _recoveryStartedAt = null;
      _recoveryCount = 0;
      _recoveryHasIndependentNetwork = false;
    }
    _reliability.value = _preferAndroidNetwork && !network
        ? LocationReliability.networkUnavailable
        : LocationReliability.normal;
    return decide(
      recoveredReference ? 'recovered_from_previous_reference' : 'accepted',
      accepted: true,
    );
  }

  bool _consistentRecoveryCandidate(Position a, Position b) {
    final distance = Geolocator.distanceBetween(
      a.latitude,
      a.longitude,
      b.latitude,
      b.longitude,
    );
    return distance <= math.max(30, a.accuracy + b.accuracy + 20);
  }

  Position? _nearestFallback(DateTime time) {
    Position? nearest;
    var gap = _networkComparisonWindow;
    for (final sample in _fallbackHistory) {
      final difference = time.difference(sample.timestamp).abs();
      if (difference < gap) {
        nearest = sample;
        gap = difference;
      }
    }
    return nearest;
  }

  bool _consistentWithNetwork(Position network, Position other) {
    final seconds =
        network.timestamp.difference(other.timestamp).inMilliseconds.abs() /
        1000;
    final speed =
        other.speed.isFinite &&
            other.speedAccuracy.isFinite &&
            other.speedAccuracy <= .8
        ? other.speed.clamp(0, 52)
        : 25.0;
    final tolerance =
        network.accuracy + other.accuracy + 12 + (speed + 5) * seconds;
    return Geolocator.distanceBetween(
          network.latitude,
          network.longitude,
          other.latitude,
          other.longitude,
        ) <=
        tolerance;
  }

  bool _plausible(Position previous, Position next) {
    final seconds =
        next.timestamp.difference(previous.timestamp).inMilliseconds / 1000;
    final tolerance = math.min(110.0, previous.accuracy + next.accuracy);
    final distance = Geolocator.distanceBetween(
      previous.latitude,
      previous.longitude,
      next.latitude,
      next.longitude,
    );
    return distance <= 25 + tolerance + 52 * seconds;
  }

  void _persistLive(Position position, {bool network = false}) {
    final now = _clock();
    const interval = Duration(seconds: 10);
    if (_lastPersisted == null || now.difference(_lastPersisted!) >= interval) {
      _lastPersisted = now;
      unawaited(_remember(position));
    }
    if (network &&
        (_lastNetworkPersisted == null ||
            now.difference(_lastNetworkPersisted!) >= interval)) {
      _lastNetworkPersisted = now;
      unawaited(_write(_networkStorage, position));
    }
  }

  Future<void> _rememberNetwork(Position position) async {
    await Future.wait([_remember(position), _write(_networkStorage, position)]);
  }

  Future<void> _remember(Position position) => _write(_storage, position);

  Future<void> _write(
    LocationPositionStorage storage,
    Position position,
  ) async {
    try {
      await storage.write(position);
    } catch (_) {
      // Persisting a fallback must never make a valid live fix fail.
    }
  }

  void _debugLog(String message) {
    if (kDebugMode) debugPrint('$_logPrefix $message');
  }

  String _describe(Position? position) {
    if (position == null) return 'null';
    final ageMs = DateTime.now().difference(position.timestamp).inMilliseconds;
    return 'accuracy=${position.accuracy.toStringAsFixed(1)} ageMs=$ageMs '
        'mocked=${position.isMocked} valid=${_isValid(position)} '
        'trusted=${_isTrustedAndroidPosition(position)}';
  }
}
