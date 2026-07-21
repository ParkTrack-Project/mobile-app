import 'dart:async';
import 'dart:math' show max;
import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, kIsWeb;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:geolocator/geolocator.dart';
import 'package:yandex_mapkit/yandex_mapkit.dart';
import '../../core/utils/nav_math.dart';
import '../../core/localization/app_localizations.dart';
import '../../core/services/yandex_web_route.dart';

enum FollowMode { free, northUp, courseUp }

class NavigationData {
  final int zoneId;
  final List<Point> route;
  final double remainingMeters;
  final int remainingSeconds;
  final double speedKmh;
  final NavTurn? nextTurn;
  final bool isOffRoute;
  final bool isRecalculating;
  final Point currentPosition;
  final double heading;
  final FollowMode followMode;

  const NavigationData({
    required this.zoneId,
    required this.route,
    required this.remainingMeters,
    required this.remainingSeconds,
    required this.speedKmh,
    required this.currentPosition,
    required this.heading,
    this.nextTurn,
    this.isOffRoute = false,
    this.isRecalculating = false,
    this.followMode = FollowMode.courseUp,
  });

  bool get hasArrived => remainingMeters < 30;
}

class NavigationNotifier extends Notifier<NavigationData?> {
  StreamSubscription<Position>? _sub;
  Timer? _recalcDebounce;
  Timer? _arrivalTimer;
  Timer? _animationTimer;
  Timer? _freeModeTimer;
  DrivingSession? _drivingSession;

  int _segmentIndex = 0;
  double _totalSeconds = 0;
  double _totalMeters = 0;
  List<Point> _route = [];
  PreparedRoute? _preparedRoute;
  double _destLat = 0;
  double _destLon = 0;
  int _zoneId = 0;
  int _navigationGeneration = 0;
  int _offRouteSamples = 0;
  FollowMode _followMode = FollowMode.courseUp;

  Point? _lastRawPos;
  Point? _targetDisplayPos;
  double? _targetHeading;
  Point? _currentDisplayPos;
  double? _currentDisplayHeading;

  @override
  NavigationData? build() {
    ref.onDispose(_disposeResources);
    return null;
  }

  Future<void> startNavigation({
    required int zoneId,
    required List<Point> route,
    required double totalSeconds,
    required double totalMeters,
    required double destLat,
    required double destLon,
    required AppStrings s,
  }) async {
    _navigationGeneration++;
    _cleanupTimers();
    await _sub?.cancel();

    _segmentIndex = 0;
    _totalSeconds = totalSeconds;
    _totalMeters = totalMeters;
    _route = route;
    _preparedRoute = PreparedRoute(route);
    if (_totalMeters <= 0) {
      _totalMeters = _preparedRoute!.totalDistance;
    }
    _destLat = destLat;
    _destLon = destLon;
    _zoneId = zoneId;
    _offRouteSamples = 0;
    _followMode = FollowMode.courseUp;

    final initial = route.first;
    _currentDisplayPos = initial;
    _targetDisplayPos = initial;
    _currentDisplayHeading = 0;
    _targetHeading = 0;
    _lastRawPos = initial;

    state = NavigationData(
      zoneId: zoneId,
      route: route,
      remainingMeters: _totalMeters,
      remainingSeconds: totalSeconds.round(),
      speedKmh: 0,
      currentPosition: initial,
      heading: 0,
      followMode: _followMode,
    );

    _sub = Geolocator.getPositionStream(
      locationSettings: _buildLocationSettings(s, active: true),
    ).listen(_onPosition, onError: (_) {});

    _animationTimer = Timer.periodic(
      const Duration(milliseconds: 33),
      (_) => _tick(),
    );
  }

  void setFollowMode(FollowMode mode) {
    _followMode = mode;
    _freeModeTimer?.cancel();
    _freeModeTimer = null;
    _updateState();
  }

  void enterFreeMode() {
    _followMode = FollowMode.free;
    _freeModeTimer?.cancel();
    _freeModeTimer = Timer(const Duration(seconds: 10), () {
      if (state != null) setFollowMode(FollowMode.courseUp);
    });
    _updateState();
  }

  void stop() {
    _navigationGeneration++;
    _disposeResources();
    state = null;
  }

  void _disposeResources() {
    _cleanupTimers();
    _sub?.cancel();
    _sub = null;
    _drivingSession?.close();
    _drivingSession = null;
    _preparedRoute = null;
    _animationTimer?.cancel();
    _animationTimer = null;
    _freeModeTimer?.cancel();
    _freeModeTimer = null;
  }

  LocationSettings _buildLocationSettings(AppStrings s, {bool active = false}) {
    final accuracy = active ? LocationAccuracy.high : LocationAccuracy.medium;
    final distanceFilter = active ? 2 : 10;

    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
      return AndroidSettings(
        accuracy: accuracy,
        distanceFilter: distanceFilter,
        intervalDuration: active ? const Duration(milliseconds: 1000) : const Duration(seconds: 5),
        foregroundNotificationConfig: ForegroundNotificationConfig(
          notificationTitle: s.appTitle,
          notificationText: s.navigationActive,
          enableWakeLock: true,
        ),
      );
    }
    return LocationSettings(
      accuracy: accuracy,
      distanceFilter: distanceFilter,
    );
  }

  void _cleanupTimers() {
    _recalcDebounce?.cancel();
    _recalcDebounce = null;
    _arrivalTimer?.cancel();
    _arrivalTimer = null;
  }

  void _onPosition(Position pos) {
    final rawPos = Point(latitude: pos.latitude, longitude: pos.longitude);
    _lastRawPos = rawPos;
    
    final preparedRoute = _preparedRoute;
    if (preparedRoute == null || !preparedRoute.isValid) return;

    final match = preparedRoute.match(rawPos, hintSegment: _segmentIndex);
    if (match.segment > _segmentIndex) _segmentIndex = match.segment;

    final offRouteThreshold = max(40.0, pos.accuracy * 1.5);
    final isSnapping = match.distanceFromRoute < offRouteThreshold;

    if (!isSnapping) {
      _offRouteSamples++;
    } else {
      _offRouteSamples = 0;
    }
    final isOffRoute = _offRouteSamples >= 3;

    _targetDisplayPos = isSnapping ? match.projectedPoint : rawPos;
    
    if (pos.heading >= 0 && pos.speed > 1.0) {
      _targetHeading = pos.heading;
    } else if (match.segment < preparedRoute.points.length - 1) {
       _targetHeading = navBearingDeg(
         preparedRoute.points[match.segment],
         preparedRoute.points[match.segment + 1],
       );
    }

    if (isOffRoute) {
      _recalcDebounce ??= Timer(
        const Duration(seconds: 3),
        () => _recalculate(rawPos),
      );
    } else {
      _recalcDebounce?.cancel();
      _recalcDebounce = null;
    }

    _updateState(pos: pos, match: match, isOffRoute: isOffRoute);
  }

  void _tick() {
    if (state == null || _targetDisplayPos == null) return;

    const lerpFactor = 0.15;
    final lat = _currentDisplayPos!.latitude + (_targetDisplayPos!.latitude - _currentDisplayPos!.latitude) * lerpFactor;
    final lon = _currentDisplayPos!.longitude + (_targetDisplayPos!.longitude - _currentDisplayPos!.longitude) * lerpFactor;
    _currentDisplayPos = Point(latitude: lat, longitude: lon);

    if (_targetHeading != null) {
      final diff = ((_targetHeading! - _currentDisplayHeading! + 540) % 360) - 180;
      _currentDisplayHeading = (_currentDisplayHeading! + diff * lerpFactor + 360) % 360;
    }

    _updateState();
  }

  void _updateState({Position? pos, RouteMatch? match, bool? isOffRoute}) {
    if (state == null) return;
    
    final preparedRoute = _preparedRoute;
    if (preparedRoute == null) return;

    final currentMatch = match ?? preparedRoute.match(_currentDisplayPos!, hintSegment: _segmentIndex);
    final remainingMeters = preparedRoute.remainingDistance(currentMatch);
    final remainingSeconds = _totalMeters > 0 
        ? (_totalSeconds * remainingMeters / _totalMeters).round()
        : 0;
    
    final nextTurn = preparedRoute.nextTurn(currentMatch);
    final remainingRoute = preparedRoute.getRemainingPolyline(currentMatch);

    state = NavigationData(
      zoneId: _zoneId,
      route: remainingRoute,
      remainingMeters: remainingMeters,
      remainingSeconds: remainingSeconds,
      speedKmh: pos != null ? (pos.speed * 3.6) : (state?.speedKmh ?? 0),
      currentPosition: _currentDisplayPos!,
      heading: _currentDisplayHeading!,
      nextTurn: nextTurn,
      isOffRoute: isOffRoute ?? state!.isOffRoute,
      isRecalculating: state!.isRecalculating,
      followMode: _followMode,
    );

    if (remainingMeters < 20) {
      _arrivalTimer ??= Timer(const Duration(seconds: 5), stop);
    }
  }

  Future<void> _recalculate(Point from) async {
    _recalcDebounce = null;
    final generation = _navigationGeneration;
    final current = state;
    if (current == null) return;

    state = NavigationData(
      zoneId: current.zoneId,
      route: current.route,
      remainingMeters: current.remainingMeters,
      remainingSeconds: current.remainingSeconds,
      speedKmh: current.speedKmh,
      currentPosition: current.currentPosition,
      heading: current.heading,
      isOffRoute: true,
      isRecalculating: true,
      followMode: current.followMode,
    );

    try {
      if (kIsWeb) {
        final webRoute = await requestYandexWebRoute(
          fromLatitude: from.latitude,
          fromLongitude: from.longitude,
          toLatitude: _destLat,
          toLongitude: _destLon,
        );
        if (webRoute == null) {
          throw StateError('Yandex Maps did not return a route');
        }
        if (state == null || generation != _navigationGeneration) {
          return;
        }
        _route = webRoute.points;
        _totalSeconds = webRoute.durationSeconds;
        _totalMeters = webRoute.distanceMeters;
      } else {
        await _drivingSession?.close();
        final rws = YandexDriving.requestRoutes(
          points: [
            RequestPoint(
              point: from,
              requestPointType: RequestPointType.wayPoint,
            ),
            RequestPoint(
              point: Point(latitude: _destLat, longitude: _destLon),
              requestPointType: RequestPointType.wayPoint,
            ),
          ],
          drivingOptions: const DrivingOptions(routesCount: 1),
        );
        _drivingSession = rws.session;
        final result = await rws.result;
        await rws.session.close();
        _drivingSession = null;

        final dr = result.routes?.firstOrNull;
        if (dr == null) {
          throw StateError('Yandex MapKit did not return a route');
        }
        if (state == null || generation != _navigationGeneration) {
          return;
        }
        _route = dr.geometry;
        _totalSeconds =
            dr.metadata.weight.timeWithTraffic.value ?? _totalSeconds;
        _totalMeters = dr.metadata.weight.distance.value ?? _totalMeters;
      }
      _preparedRoute = PreparedRoute(_route);
      _segmentIndex = 0;

      if (_totalMeters == 0 && _preparedRoute!.isValid) {
        _totalMeters = _preparedRoute!.totalDistance;
        _totalSeconds = _totalMeters / 10;
      }

      final s = state!;
      state = NavigationData(
        zoneId: s.zoneId,
        route: _route,
        remainingMeters: _totalMeters,
        remainingSeconds: _totalSeconds.round(),
        speedKmh: s.speedKmh,
        currentPosition: s.currentPosition,
        heading: s.heading,
        isOffRoute: false,
        isRecalculating: false,
        followMode: _followMode,
      );
    } catch (_) {
      final s = state;
      if (s != null) {
        state = NavigationData(
          zoneId: s.zoneId,
          route: s.route,
          remainingMeters: s.remainingMeters,
          remainingSeconds: s.remainingSeconds,
          speedKmh: s.speedKmh,
          currentPosition: s.currentPosition,
          heading: s.heading,
          isOffRoute: true,
          isRecalculating: false,
          followMode: _followMode,
        );
      }
    }
  }
}

final navigationProvider =
    NotifierProvider<NavigationNotifier, NavigationData?>(
      NavigationNotifier.new,
    );
