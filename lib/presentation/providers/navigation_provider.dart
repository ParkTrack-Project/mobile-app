import 'dart:async';
import 'dart:math' show max, min;
import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, kIsWeb, protected;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:geolocator/geolocator.dart';
import 'package:yandex_mapkit/yandex_mapkit.dart';
import '../../core/utils/nav_math.dart';
import '../../core/utils/maneuver_signal.dart';
import '../../core/localization/app_localizations.dart';
import '../../core/services/yandex_web_route.dart';
import 'app_providers.dart';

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
  final bool hasMoved;
  final bool isSnapped;
  final bool isNearDestination;
  final List<NavigationRouteLine> lines;
  final RouteMatch? routeMatch;
  final PreparedRoute? preparedRoute;
  final CursorForecast? cursorForecast;
  final int? fixId;
  final ({String key, String side})? maneuverSignal;

  const NavigationData({
    required this.zoneId,
    required this.route,
    required this.remainingMeters,
    required this.remainingSeconds,
    required this.speedKmh,
    required this.currentPosition,
    required this.heading,
    this.hasMoved = false,
    this.isSnapped = false,
    this.isNearDestination = true,
    this.lines = const [],
    this.routeMatch,
    this.preparedRoute,
    this.cursorForecast,
    this.fixId,
    this.maneuverSignal,
    this.nextTurn,
    this.isOffRoute = false,
    this.isRecalculating = false,
  });

  bool get hasArrived => isNearDestination && remainingMeters < 30;

  List<Point> advancedAlongRouteFrom(NavigationData? previous) {
    final from = previous?.routeMatch;
    final to = routeMatch;
    if (previous == null ||
        from == null ||
        to == null ||
        !identical(route, previous.route) ||
        !previous.isSnapped ||
        !isSnapped ||
        to.segment + to.t <= from.segment + from.t) {
      return const [];
    }
    return [
      previous.currentPosition,
      ...route.getRange(from.segment + 1, to.segment + 1),
      currentPosition,
    ];
  }
}

class NavigationNotifier extends Notifier<NavigationData?> {
  StreamSubscription<Position>? _sub;
  Timer? _arrivalTimer;
  DrivingSession? _drivingSession;

  int _segmentIndex = 0;
  double _totalSeconds = 0;
  double _totalMeters = 0;
  List<Point> _route = [];
  PreparedRoute? _preparedRoute;
  Point? _destination;
  int _zoneId = 0;
  int _navigationGeneration = 0;
  bool _snapped = false;
  bool _recalculating = false;
  DateTime? _retryAfter;
  Position? _headingOrigin;
  double? _course;
  Point? _lastPosition;
  DateTime? _lastFixAt;
  double _speedKmh = 0;
  double _forecastSpeedMps = 0;
  CursorForecast? _cursorForecast;
  int? _cursorFixId;
  int? _firstUTurnIndex;
  bool? _firstUTurnRight;
  ManeuverSignalTracker? _signalTracker;
  SignalCommand? _signalCommand;
  int _signalRouteRevision = 0;

  @override
  NavigationData? build() {
    ref.onDispose(_disposeResources);
    return null;
  }

  Future<void> startNavigation({
    required int zoneId,
    required List<Point> route,
    List<RouteTraffic> traffic = const [],
    int? firstUTurnIndex,
    bool? firstUTurnRight,
    required Point initialPosition,
    required double totalSeconds,
    required double totalMeters,
    required double destLat,
    required double destLon,
    required AppStrings s,
    List<dynamic> signalTopology = const [],
  }) async {
    final generation = ++_navigationGeneration;
    _arrivalTimer?.cancel();
    _arrivalTimer = null;
    final subscription = _sub;
    _sub = null;
    final session = _drivingSession;
    _drivingSession = null;
    if (session != null) unawaited(session.close());
    await subscription?.cancel();
    if (generation != _navigationGeneration) return;

    _destination = Point(latitude: destLat, longitude: destLon);
    _zoneId = zoneId;
    _headingOrigin = null;
    _course = null;
    _lastPosition = initialPosition;
    _lastFixAt = null;
    _speedKmh = 0;
    _forecastSpeedMps = 0;
    _recalculating = false;
    _retryAfter = null;
    _setRoute(
      route,
      totalSeconds,
      totalMeters,
      traffic,
      firstUTurnIndex: firstUTurnIndex,
      firstUTurnRight: firstUTurnRight,
      signalTopology: signalTopology,
    );
    _publishPosition(initialPosition);

    _sub = ref
        .read(preferredLocationServiceProvider)
        .watchCurrentPosition(
          locationSettings: _buildLocationSettings(s),
          preferPreciseStream: true,
        )
        .listen(_onPosition, onError: (_) {});
  }

  void stop() {
    _disposeResources();
    state = null;
  }

  void _disposeResources() {
    _navigationGeneration++;
    _arrivalTimer?.cancel();
    _arrivalTimer = null;
    _sub?.cancel();
    _sub = null;
    _drivingSession?.close();
    _drivingSession = null;
    _preparedRoute = null;
    _signalTracker = null;
    _signalCommand = null;
  }

  LocationSettings _buildLocationSettings(AppStrings s) {
    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
      return AndroidSettings(
        accuracy: LocationAccuracy.high,
        distanceFilter: 0,
        intervalDuration: const Duration(milliseconds: 500),
        foregroundNotificationConfig: ForegroundNotificationConfig(
          notificationTitle: s.appTitle,
          notificationText: s.navigationActive,
          enableWakeLock: true,
        ),
      );
    }
    return const LocationSettings(
      accuracy: LocationAccuracy.high,
      distanceFilter: 0,
    );
  }

  void _setRoute(
    List<Point> points,
    double seconds,
    double meters,
    List<RouteTraffic> traffic, {
    int? firstUTurnIndex,
    bool? firstUTurnRight,
    required List<dynamic> signalTopology,
  }) {
    _firstUTurnIndex = firstUTurnIndex;
    _firstUTurnRight = firstUTurnRight;
    final prepared = PreparedRoute(
      points,
      traffic: traffic,
      firstUTurnIndex: firstUTurnIndex,
      firstUTurnRight: firstUTurnRight,
    );
    _route = prepared.points;
    _preparedRoute = prepared;
    _signalRouteRevision++;
    _signalTracker = kIsWeb
        ? buildManeuverSignalTracker(prepared, signalTopology)
        : null;
    _signalCommand = null;
    _totalMeters = meters > 0 ? meters : prepared.totalDistance;
    _totalSeconds = seconds > 0 ? seconds : _totalMeters / 10;
    _segmentIndex = 0;
    _snapped = true;
    _cursorForecast = null;
    _cursorFixId = null;
  }

  void setRouteMetadata(
    List<Point> route,
    List<RouteTraffic> traffic, {
    int? firstUTurnIndex,
    bool? firstUTurnRight,
    List<Point>? equivalentGeometry,
  }) {
    final current = _lastPosition;
    if (!identical(state?.route, route) ||
        (traffic.isEmpty && firstUTurnIndex == null) ||
        current == null) {
      return;
    }
    if (firstUTurnIndex != null) {
      _firstUTurnIndex = firstUTurnIndex;
      _firstUTurnRight = firstUTurnRight;
    }
    if (equivalentGeometry != null) {
      _route = List.unmodifiable(equivalentGeometry);
      _cursorForecast = null;
      _cursorFixId = null;
      _signalTracker = null;
      _signalCommand = null;
    }
    _preparedRoute = PreparedRoute(
      _route,
      traffic: traffic,
      firstUTurnIndex: _firstUTurnIndex,
      firstUTurnRight: _firstUTurnRight,
    );
    _publishPosition(current);
  }

  void _onPosition(Position position) {
    final lastFixAt = _lastFixAt;
    if ((lastFixAt != null && !position.timestamp.isAfter(lastFixAt)) ||
        DateTime.now().difference(position.timestamp) >
            const Duration(seconds: 15)) {
      return;
    }
    _lastFixAt = position.timestamp;
    final current = Point(
      latitude: position.latitude,
      longitude: position.longitude,
    );
    _lastPosition = current;
    final speed = position.speed.isFinite ? max(0.0, position.speed) : 0.0;
    _speedKmh = min(300.0, speed * 3.6);
    _updateCourse(position, current, speed);
    _publishPosition(current, fromFix: true, signalSample: position);

    final nav = state;
    if (nav == null) return;
    if (nav.hasArrived) {
      _arrivalTimer ??= Timer(const Duration(seconds: 3), stop);
      return;
    }
    _arrivalTimer?.cancel();
    _arrivalTimer = null;

    final retryAfter = _retryAfter;
    if (nav.isOffRoute &&
        !_recalculating &&
        (retryAfter == null || !DateTime.now().isBefore(retryAfter))) {
      unawaited(_recalculate(current));
    }
  }

  void _updateCourse(Position position, Point current, double speed) {
    final origin = _headingOrigin;
    if (origin == null || !position.timestamp.isAfter(origin.timestamp)) {
      _headingOrigin ??= position;
      if (speed >= 1.2 && _hasTravelBearing(position)) {
        _course = position.heading;
      }
      return;
    }

    final previous = Point(
      latitude: origin.latitude,
      longitude: origin.longitude,
    );
    final displacement = navDistanceM(previous, current);
    final elapsed = position.timestamp.difference(origin.timestamp);
    final measuredSpeed = displacement * 1000000 / elapsed.inMicroseconds;
    final error = max(
      origin.accuracy.isFinite ? origin.accuracy : 20.0,
      position.accuracy.isFinite ? position.accuracy : 20.0,
    );
    if (speed >= 1.2 && _hasTravelBearing(position)) {
      _course = position.heading;
      _headingOrigin = position;
    } else if (displacement >= max(3.0, error) && measuredSpeed >= 1.2) {
      _course = navBearingDeg(previous, current);
      _headingOrigin = position;
      if (speed == 0) _speedKmh = min(300.0, measuredSpeed * 3.6);
    } else if (elapsed > const Duration(seconds: 4)) {
      _headingOrigin = position;
    }
  }

  bool _hasTravelBearing(Position position) =>
      position.heading.isFinite &&
      position.heading >= 0 &&
      position.heading < 360 &&
      (position.headingAccuracy <= 45 || !position.headingAccuracy.isFinite);

  void _publishPosition(
    Point point, {
    bool fromFix = false,
    Position? signalSample,
  }) {
    final prepared = _preparedRoute;
    if (prepared == null || !prepared.isValid) return;
    final match = prepared.match(point, hintSegment: _segmentIndex);
    _segmentIndex = match.segment;
    final offset = match.distanceFromRoute;
    _snapped = _snapped ? offset <= 40 : offset <= 30;
    final remaining = prepared.remainingDistance(match);
    final fraction = prepared.totalDistance > 0
        ? remaining / prepared.totalDistance
        : 0.0;
    if (fromFix) {
      _cursorFixId = _lastFixAt?.microsecondsSinceEpoch;
      final measuredSpeed = _speedKmh / 3.6;
      _forecastSpeedMps = measuredSpeed < 0.7 || _forecastSpeedMps == 0
          ? measuredSpeed
          : _forecastSpeedMps * 0.35 + measuredSpeed * 0.65;
      final course = _course;
      _cursorForecast = _snapped && remaining > 30 && course != null
          ? prepared.cursorForecast(
              match,
              speedMps: _forecastSpeedMps,
              heading: course,
            )
          : null;
    }

    if (signalSample != null && _signalTracker != null) {
      final accuracy = signalSample.accuracy;
      final bearing = navBearingDeg(
        prepared.points[match.segment],
        prepared.points[match.segment + 1],
      );
      final headingError = (bearing - signalSample.heading + 540) % 360 - 180;
      final fixAge = DateTime.now().difference(signalSample.timestamp).abs();
      _signalCommand = _signalTracker!.update(
        remaining: remaining,
        speedMps: signalSample.speed,
        speedAccuracy: signalSample.speedAccuracy,
        sampleMilliseconds: signalSample.timestamp.millisecondsSinceEpoch,
        positionAccuracy: accuracy,
        reliable:
            _snapped &&
            !_recalculating &&
            accuracy.isFinite &&
            accuracy >= 0 &&
            accuracy <= 20 &&
            fixAge <= const Duration(milliseconds: 2500) &&
            offset <= 12 &&
            (!_hasTravelBearing(signalSample) || headingError.abs() <= 55),
      );
    }
    final signal = _recalculating ? null : _signalCommand;
    state = NavigationData(
      zoneId: _zoneId,
      route: _route,
      lines: prepared.remainingLines(match),
      routeMatch: match,
      preparedRoute: prepared,
      cursorForecast: _cursorForecast,
      fixId: _cursorFixId,
      maneuverSignal: signal == null
          ? null
          : (
              key: '$_signalRouteRevision/${signal.decision}',
              side: signal.side,
            ),
      remainingMeters: remaining,
      remainingSeconds: (_totalSeconds * fraction).round(),
      speedKmh: _speedKmh,
      currentPosition: _snapped ? match.projectedPoint : point,
      heading: _course ?? 0,
      hasMoved: _course != null,
      isSnapped: _snapped,
      isNearDestination: navDistanceM(point, prepared.points.last) < 30,
      nextTurn: prepared.nextTurn(match),
      isOffRoute: offset > 60,
      isRecalculating: _recalculating,
    );
  }

  Future<void> _recalculate(Point from) async {
    final generation = _navigationGeneration;
    final destination = _destination;
    if (destination == null) return;
    _recalculating = true;
    _publishPosition(from);
    try {
      final route = await requestRoute(from, destination);
      if (generation != _navigationGeneration) return;
      if (route == null || route.points.length < 2) {
        throw StateError('The routing service did not return a driving route');
      }
      _setRoute(
        route.points,
        route.durationSeconds,
        route.distanceMeters,
        route.traffic,
        firstUTurnIndex: route.firstUTurnIndex,
        firstUTurnRight: route.firstUTurnRight,
        signalTopology: route.signalTopology,
      );
      _retryAfter = null;
    } catch (_) {
      if (generation != _navigationGeneration) return;
      _retryAfter = DateTime.now().add(const Duration(seconds: 3));
    } finally {
      if (generation == _navigationGeneration) {
        _recalculating = false;
        _publishPosition(_lastPosition ?? from);
      }
    }
  }

  @protected
  Future<YandexRoute?> requestRoute(Point from, Point to) async {
    if (kIsWeb) {
      return requestYandexWebRoute(
        fromLatitude: from.latitude,
        fromLongitude: from.longitude,
        toLatitude: to.latitude,
        toLongitude: to.longitude,
      );
    }
    final request = YandexDriving.requestRoutes(
      points: [
        RequestPoint(point: from, requestPointType: RequestPointType.wayPoint),
        RequestPoint(point: to, requestPointType: RequestPointType.wayPoint),
      ],
      drivingOptions: const DrivingOptions(routesCount: 1),
    );
    _drivingSession = request.session;
    try {
      final result = await request.result.timeout(const Duration(seconds: 15));
      final route = result.routes?.firstOrNull;
      if (route == null) return null;
      return YandexRoute.fromMapKit(route);
    } finally {
      if (identical(_drivingSession, request.session)) {
        _drivingSession = null;
        await request.session.close();
      }
    }
  }
}

final navigationProvider =
    NotifierProvider<NavigationNotifier, NavigationData?>(
      NavigationNotifier.new,
    );
