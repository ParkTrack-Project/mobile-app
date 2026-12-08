import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:geolocator/geolocator.dart';

import '../storage/location_storage.dart';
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

typedef LocationInput = ({Position position, bool network, bool gps});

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
          .where((value) => value is Map && value['provider'] == 'gps')
          .map(Position.fromMap);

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
  }) => !kIsWeb && defaultTargetPlatform == TargetPlatform.android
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
        ? Position.fromMap(value)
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
      return Position.fromMap(value);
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
           (!kIsWeb && defaultTargetPlatform == TargetPlatform.android);

  static const _fallbackStreamRetryDelay = Duration(seconds: 1);
  static const _liveFixMaxAge = Duration(seconds: 15);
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
  bool _fallbackSuspect = false;
  bool _acceptedFromGps = false;
  bool? _networkProviderAvailable;
  final _reliability = ValueNotifier(LocationReliability.normal);

  ValueListenable<LocationReliability> get reliability => _reliability;
  bool? get networkProviderAvailable => _networkProviderAvailable;

  String get acceptedSource => _accepted == null
      ? 'none'
      : identical(_accepted, _lastNetwork)
      ? 'android-network'
      : _acceptedFromGps
      ? 'android-gps'
      : kIsWeb
      ? 'browser'
      : 'platform-provider-unexposed';

  bool isAccepted(Position position) => identical(_accepted, position);

  Position? get recentAcceptedPosition {
    final fix = _accepted;
    return fix != null && LocationAccuracyPolicy.isRecent(fix, _clock())
        ? fix
        : null;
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
      yield* input
          .where(
            (fix) => _accept(fix.position, network: fix.network, gps: fix.gps),
          )
          .map((fix) => fix.position);
      return;
    }
    await _ensureLocationAccess();
    final settings = _preferAndroidNetwork
        ? AndroidSettings(
            accuracy: LocationAccuracy.high,
            intervalDuration: const Duration(milliseconds: 500),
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
          unawaited(_remember(position));
          return position;
        });
  }

  Stream<Position> _watchAndroidPositions(LocationSettings fallbackSettings) {
    late final StreamController<Position> controller;
    StreamSubscription<NetworkPositionUpdate>? networkSubscription;
    StreamSubscription<Position>? fallbackSubscription;
    Timer? fallbackTimer;
    Timer? fallbackRetryTimer;
    var fallbackGeneration = 0;
    var fallbackActive = false;
    var cancelled = false;

    void emit(Position position) {
      controller.add(position);
    }

    Future<void> cancelFallbackSubscription() async {
      final subscription = fallbackSubscription;
      fallbackSubscription = null;
      if (subscription != null) await subscription.cancel();
    }

    void startFallback(int generation) {
      if (cancelled ||
          generation != fallbackGeneration ||
          fallbackSubscription != null) {
        return;
      }
      fallbackActive = true;
      if (!_fallbackSuspect) {
        _reliability.value = LocationReliability.networkUnavailable;
      }
      _debugLog('watch fallback start generation=$generation');
      fallbackSubscription = _platform
          .getPositionStream(locationSettings: fallbackSettings)
          .listen(
            (position) {
              if (cancelled ||
                  !fallbackActive ||
                  generation != fallbackGeneration ||
                  !_accept(
                    position,
                    network: false,
                    gps: _platform is GeolocatorLocationPlatformClient,
                  )) {
                _debugLog('watch fallback rejected=${_describe(position)}');
                return;
              }
              _debugLog(
                'watch source=$acceptedSource result=${_describe(position)}',
              );
              unawaited(_remember(position));
              emit(position);
            },
            onError: (Object error, StackTrace stackTrace) {
              if (cancelled || generation != fallbackGeneration) return;
              _debugLog('watch fallback error=$error retry=true');
              fallbackSubscription = null;
              if (error is PlatformException &&
                  (error.code == 'PERMISSION_DENIED' ||
                      error.code == 'GPS_PROVIDER_UNAVAILABLE')) {
                return;
              }
              fallbackRetryTimer?.cancel();
              fallbackRetryTimer = Timer(_fallbackStreamRetryDelay, () {
                startFallback(generation);
              });
            },
            onDone: () {
              if (cancelled || generation != fallbackGeneration) return;
              _debugLog('watch fallback done retry=true');
              fallbackSubscription = null;
              fallbackRetryTimer?.cancel();
              fallbackRetryTimer = Timer(_fallbackStreamRetryDelay, () {
                startFallback(generation);
              });
            },
            cancelOnError: true,
          );
    }

    void armFallback({DateTime? lastNetworkFixAt}) {
      if (fallbackActive || (fallbackTimer?.isActive ?? false)) return;
      fallbackTimer?.cancel();
      fallbackRetryTimer?.cancel();
      fallbackActive = false;
      final generation = ++fallbackGeneration;
      final untilStale = lastNetworkFixAt == null
          ? networkFallbackDelay
          : lastNetworkFixAt.add(_liveFixMaxAge).difference(DateTime.now());
      final delay = untilStale < networkFallbackDelay
          ? untilStale
          : networkFallbackDelay;
      fallbackTimer = Timer(delay, () {
        _debugLog(
          'watch fallback armed reason=no_network_fix '
          'delayMs=${delay.inMilliseconds}',
        );
        startFallback(generation);
      });
    }

    void onNetworkUpdate(NetworkPositionUpdate update) {
      if (cancelled) return;
      _networkProviderAvailable = update.providerAvailable;
      final position = update.position;
      NavigationTrace.sink?.call('provider', {
        'source': 'android-network',
        'available': update.providerAvailable,
      }, true);
      if (position != null && _accept(position, network: true)) {
        _debugLog(
          'watch source=network providerAvailable=${update.providerAvailable} '
          'result=${_describe(position)}',
        );
        fallbackTimer?.cancel();
        fallbackRetryTimer?.cancel();
        fallbackActive = false;
        fallbackGeneration++;
        unawaited(cancelFallbackSubscription());
        unawaited(_rememberNetwork(position));
        emit(position);
        armFallback(lastNetworkFixAt: position.timestamp);
        return;
      }
      if (!update.providerAvailable) {
        _debugLog('watch network providerAvailable=false fallback=true');
        armFallback();
        return;
      }
    }

    Future<void> cancelAll() async {
      cancelled = true;
      fallbackTimer?.cancel();
      fallbackRetryTimer?.cancel();
      fallbackGeneration++;
      await networkSubscription?.cancel();
      networkSubscription = null;
      await cancelFallbackSubscription();
    }

    void start() {
      _networkProviderAvailable = null;
      armFallback();
      networkSubscription = _networkSource.watchPositions().listen(
        onNetworkUpdate,
        onError: (Object error, StackTrace stackTrace) {
          if (error is PlatformException &&
              error.code == 'NETWORK_PROVIDER_UNAVAILABLE') {
            _networkProviderAvailable = false;
          }
          _debugLog('watch network error=$error fallbackGraceContinues=true');
          // A silent network stream keeps the five-second GPS grace period
          // active and can recover if the Android provider resumes.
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

  bool _accept(Position position, {required bool network, bool gps = false}) {
    final now = _clock();
    final trace = NavigationTrace.sink;
    final source = network
        ? 'android-network'
        : gps
        ? 'android-gps'
        : kIsWeb
        ? 'browser'
        : 'platform-provider-unexposed';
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
    }, false);
    bool decide(String reason, {bool accepted = false}) {
      trace?.call('location_decision', {
        'source': source,
        'measurementMs': position.timestamp.millisecondsSinceEpoch,
        'accepted': accepted,
        'reason': reason,
        'reliability': _reliability.value.name,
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
    final previous = network ? _lastNetwork : _accepted;
    if (previous != null && !position.timestamp.isAfter(previous.timestamp)) {
      return decide('duplicate_or_out_of_order');
    }
    if (previous != null && !_plausible(previous, position)) {
      if (!network) {
        if (_preferAndroidNetwork) _fallbackSuspect = true;
        _reliability.value = LocationReliability.suspicious;
      }
      _debugLog('rejected source=${network ? 'network' : 'platform'} jump');
      return decide('implausible_displacement');
    }
    if (network) {
      _lastNetwork = position;
      _fallbackSuspect = false;
    } else {
      final trusted = _lastNetwork;
      if (_fallbackSuspect) return decide('fallback_quarantine');
      if (trusted != null && LocationAccuracyPolicy.isRecent(trusted, now)) {
        return decide('preferred_network_fix');
      }
    }
    _accepted = position;
    _acceptedFromGps = gps;
    _reliability.value = _preferAndroidNetwork && !network
        ? LocationReliability.networkUnavailable
        : LocationReliability.normal;
    return decide('accepted', accepted: true);
  }

  bool _plausible(Position previous, Position next) {
    final seconds =
        next.timestamp.difference(previous.timestamp).inMilliseconds / 1000;
    final tolerance = math.min(500.0, previous.accuracy + next.accuracy);
    final distance = Geolocator.distanceBetween(
      previous.latitude,
      previous.longitude,
      next.latitude,
      next.longitude,
    );
    return distance <= 80 + tolerance + 65 * seconds;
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
