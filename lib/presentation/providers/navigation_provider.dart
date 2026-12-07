import 'dart:async';
import 'dart:math' show max, min;
import 'package:flutter/foundation.dart'
    show debugPrint, kDebugMode, kIsWeb, protected;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:geolocator/geolocator.dart';
import 'package:yandex_mapkit/yandex_mapkit.dart';
import '../../core/utils/nav_math.dart';
import '../../core/utils/brake_light_controller.dart';
import '../../core/utils/headlight_reach.dart';
import '../../core/utils/navigation_lanes.dart';
import '../../core/utils/maneuver_signal.dart';
import '../../core/services/yandex_web_route.dart';
import '../../core/services/preferred_location_service.dart';
import '../../core/network/api_exception.dart';
import 'app_providers.dart';

class NavigationData {
  final int zoneId;
  final List<Point> route;
  final double remainingMeters;
  final int remainingSeconds;
  final double speedKmh;
  final NavTurn? nextTurn;
  final List<NavigationLane> laneGuidance;
  final bool isOffRoute;
  final bool isRecalculating;
  final bool rerouteFailed;
  final bool locationUncertain;
  final double? distanceToRouteStart;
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
  final double brakeLightIntensity;
  final double headlightReach;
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
    this.brakeLightIntensity = 0,
    this.headlightReach = 1,
    this.maneuverSignal,
    this.nextTurn,
    this.laneGuidance = const [],
    this.isOffRoute = false,
    this.isRecalculating = false,
    this.rerouteFailed = false,
    this.locationUncertain = false,
    this.distanceToRouteStart,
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
  static const _snapEnterMeters = 10.0;
  static const _snapExitMeters = 20.0;
  static const _offRouteMeters = 30.0;

  StreamSubscription<Position>? _sub;
  Timer? _arrivalTimer;
  Timer? _signalTimer;
  Timer? _lightingFixExpiry;
  final _brakeLights = BrakeLightController();
  final _headlight = HeadlightReach();
  DrivingSession? _drivingSession;
  YandexWebRouteCancellation? _webRouteCancellation;

  int _segmentIndex = 0;
  double _totalSeconds = 0;
  double _totalMeters = 0;
  List<Point> _route = [];
  PreparedRoute? _preparedRoute;
  PreparedRoute? _departureApproach;
  Point? _destination;
  int _zoneId = 0;
  int _navigationGeneration = 0;
  bool _snapped = false;
  bool _recalculating = false;
  Object? _manualRouteRequest;
  bool _locationUncertain = false;
  double _positionAccuracy = 0;
  RouteMatch? _confirmedMatch;
  bool _rerouteFailed = false;
  int _locationRevision = 0;
  DateTime? _retryAfter;
  Point? _lastRerouteOrigin;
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
  List<double> _maneuverPositions = const [];
  Map<double, String> _outgoingStreetNames = const {};
  List<RouteLaneSign> _routeLaneSigns = const [];
  RouteLaneIndex? _laneIndex;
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
    DateTime? initialFixAt,
    double initialAccuracy = 0,
    Point? requestedOrigin,
    List<double> maneuverPositions = const [],
    required double totalSeconds,
    required double totalMeters,
    required double destLat,
    required double destLon,
    List<RouteLaneSign> routeLaneSigns = const [],
    Map<double, String> outgoingStreetNames = const {},
    List<dynamic> signalTopology = const [],
  }) async {
    final generation = ++_navigationGeneration;
    _arrivalTimer?.cancel();
    _signalTimer?.cancel();
    _arrivalTimer = null;
    _lightingFixExpiry?.cancel();
    _brakeLights.reset();
    _headlight.reset();
    final subscription = _sub;
    _sub = null;
    final session = _drivingSession;
    _drivingSession = null;
    _webRouteCancellation?.cancel();
    _webRouteCancellation = null;
    if (session != null) unawaited(session.close());
    await subscription?.cancel();
    if (generation != _navigationGeneration) return;

    _destination = Point(latitude: destLat, longitude: destLon);
    _zoneId = zoneId;
    _headingOrigin = null;
    _course = null;
    _snapped = true;
    _lastPosition = initialPosition;
    _lastFixAt = initialFixAt;
    _speedKmh = 0;
    _forecastSpeedMps = 0;
    _recalculating = false;
    _locationUncertain = false;
    _positionAccuracy = initialAccuracy;
    _confirmedMatch = null;
    _rerouteFailed = false;
    _retryAfter = null;
    _lastRerouteOrigin = null;
    _setRoute(
      route,
      totalSeconds,
      totalMeters,
      traffic,
      firstUTurnIndex: firstUTurnIndex,
      firstUTurnRight: firstUTurnRight,
      outgoingStreetNames: outgoingStreetNames,
      routeLaneSigns: routeLaneSigns,
      signalTopology: signalTopology,
      requestedOrigin: requestedOrigin,
      maneuverPositions: maneuverPositions,
    );
    _publishPosition(initialPosition);
    _armLocationSignalTimeout();
    if (kIsWeb) {
      debugPrint(
        '[ParkTrackRoute] start: vertices=${route.length}, '
        'namedManeuvers=${outgoingStreetNames.length}, trafficEdges=${traffic.length}, '
        'providerDeparture=${requestedOrigin != null}, '
        'fixAgeMs=${initialFixAt == null ? null : DateTime.now().difference(initialFixAt).inMilliseconds}',
      );
    }

    String? lastLocationError;
    _sub = ref
        .read(preferredLocationServiceProvider)
        .watchCurrentPosition()
        .listen(
          _onPosition,
          onError: (Object error) {
            if (kIsWeb && lastLocationError != error.toString()) {
              lastLocationError = error.toString();
              debugPrint(
                '[ParkTrackRoute] location stream: $lastLocationError',
              );
            }
          },
        );
  }

  void stop() {
    _disposeResources();
    state = null;
  }

  void _disposeResources() {
    _navigationGeneration++;
    _manualRouteRequest = null;
    _arrivalTimer?.cancel();
    _arrivalTimer = null;
    _signalTimer?.cancel();
    _signalTimer = null;
    _lightingFixExpiry?.cancel();
    _brakeLights.reset();
    _headlight.reset();
    _sub?.cancel();
    _sub = null;
    _drivingSession?.close();
    _drivingSession = null;
    _webRouteCancellation?.cancel();
    _webRouteCancellation = null;
    _route = const [];
    _preparedRoute = null;
    _departureApproach = null;
    _cursorForecast = null;
    _maneuverPositions = const [];
    _outgoingStreetNames = const {};
    _routeLaneSigns = const [];
    _laneIndex = null;
    _signalTracker = null;
    _signalCommand = null;
  }

  Point? get destination => _destination;

  Object? beginAlternativeRequest() {
    if (state == null || _recalculating || _manualRouteRequest != null) {
      return null;
    }
    return _manualRouteRequest = Object();
  }

  void finishAlternativeRequest(Object token) {
    if (identical(_manualRouteRequest, token)) _manualRouteRequest = null;
  }

  bool replaceGuidedRoute(YandexRoute route, Position fix) {
    if (state == null ||
        _locationUncertain ||
        _recalculating ||
        !route.hasValidGeometry ||
        !identical(
          ref.read(preferredLocationServiceProvider).recentAcceptedPosition,
          fix,
        )) {
      return false;
    }
    _arrivalTimer?.cancel();
    _arrivalTimer = null;
    _rerouteFailed = false;
    _retryAfter = null;
    _lastRerouteOrigin = null;
    _setRoute(
      route.points,
      route.durationSeconds,
      route.distanceMeters,
      route.traffic,
      firstUTurnIndex: route.firstUTurnIndex,
      firstUTurnRight: route.firstUTurnRight,
      maneuverPositions: route.maneuverPositions,
      requestedOrigin: route.requestedOrigin,
      outgoingStreetNames: route.outgoingStreetNames,
      routeLaneSigns: route.routeLaneSigns,
      signalTopology: route.signalTopology,
    );
    _publishPosition(Point(latitude: fix.latitude, longitude: fix.longitude));
    return true;
  }

  void _setRoute(
    List<Point> points,
    double seconds,
    double meters,
    List<RouteTraffic> traffic, {
    int? firstUTurnIndex,
    bool? firstUTurnRight,
    required Map<double, String> outgoingStreetNames,
    required List<RouteLaneSign> routeLaneSigns,
    required List<dynamic> signalTopology,
    Point? requestedOrigin,
    required List<double> maneuverPositions,
  }) {
    _firstUTurnIndex = firstUTurnIndex;
    _firstUTurnRight = firstUTurnRight;
    _maneuverPositions = maneuverPositions;
    _outgoingStreetNames = Map.unmodifiable(outgoingStreetNames);
    final prepared = PreparedRoute(
      points,
      traffic: traffic,
      firstUTurnIndex: firstUTurnIndex,
      firstUTurnRight: firstUTurnRight,
      outgoingStreetNames: _outgoingStreetNames,
      maneuverPositions: maneuverPositions,
    );
    _route = prepared.points;
    _preparedRoute = prepared;
    _setLaneSigns(prepared, routeLaneSigns);
    _signalRouteRevision++;
    _signalTracker = kIsWeb
        ? buildManeuverSignalTracker(prepared, signalTopology)
        : null;
    _signalCommand = null;
    _confirmedMatch = null;
    _departureApproach =
        requestedOrigin != null &&
            prepared.isValid &&
            navDistanceM(requestedOrigin, points.first) > 40
        ? PreparedRoute([requestedOrigin, points.first])
        : null;
    _totalMeters = meters > 0 ? meters : prepared.totalDistance;
    _totalSeconds = seconds > 0 ? seconds : _totalMeters / 10;
    _segmentIndex = 0;
    _cursorForecast = null;
    _cursorFixId = null;
  }

  void setRouteMetadata(
    List<Point> route,
    List<RouteTraffic> traffic, {
    int? firstUTurnIndex,
    bool? firstUTurnRight,
    List<Point>? equivalentGeometry,
    List<double> maneuverPositions = const [],
    Map<double, String>? outgoingStreetNames,
    List<RouteLaneSign>? routeLaneSigns,
  }) {
    final current = _lastPosition;
    if (!identical(state?.route, route) ||
        (traffic.isEmpty &&
            firstUTurnIndex == null &&
            maneuverPositions.isEmpty &&
            outgoingStreetNames == null &&
            routeLaneSigns == null) ||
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
    if (outgoingStreetNames != null || equivalentGeometry != null) {
      _outgoingStreetNames = Map.unmodifiable(outgoingStreetNames ?? const {});
    }
    if (maneuverPositions.isNotEmpty) _maneuverPositions = maneuverPositions;
    final prepared = PreparedRoute(
      _route,
      traffic: traffic,
      firstUTurnIndex: _firstUTurnIndex,
      firstUTurnRight: _firstUTurnRight,
      outgoingStreetNames: _outgoingStreetNames,
      maneuverPositions: _maneuverPositions,
    );
    _preparedRoute = prepared;
    _setLaneSigns(
      prepared,
      routeLaneSigns ??
          (equivalentGeometry == null ? _routeLaneSigns : const []),
    );
    _publishPosition(current);
  }

  void _setLaneSigns(PreparedRoute route, List<RouteLaneSign> signs) {
    _routeLaneSigns = List.unmodifiable(signs);
    _laneIndex = signs.isEmpty ? null : RouteLaneIndex(route, signs);
  }

  void _onPosition(Position position) {
    final lastFixAt = _lastFixAt;
    if ((lastFixAt != null &&
            !position.timestamp.isAfter(lastFixAt) &&
            !ref.read(preferredLocationServiceProvider).isAccepted(position)) ||
        !LocationAccuracyPolicy.isRecent(position, DateTime.now())) {
      return;
    }
    if (!LocationAccuracyPolicy.isValid(position)) return;
    _lastFixAt = position.timestamp;
    _positionAccuracy = position.accuracy;
    _locationUncertain = false;
    _armLocationSignalTimeout();
    _headlight.update(
      position.timestamp,
      position.speed,
      position.speedAccuracy,
      position.accuracy,
    );
    final current = Point(
      latitude: position.latitude,
      longitude: position.longitude,
    );
    final previousPoint = _lastPosition;
    _lastPosition = current;
    _brakeLights.update(
      time: position.timestamp,
      speed: position.speed,
      speedError: position.speedAccuracy,
      positionError: position.accuracy,
      displacement: previousPoint == null
          ? 0
          : navDistanceM(previousPoint, current),
    );
    _lightingFixExpiry?.cancel();
    if (_brakeLights.intensity > 0 || _headlight.multiplier != 1) {
      _lightingFixExpiry = Timer(BrakeLightController.sampleTimeout, () {
        _brakeLights.reset();
        _headlight.reset();
        if (_lastPosition case final last? when state != null) {
          _publishPosition(last);
        }
      });
    }
    final speed = position.speed.isFinite ? max(0.0, position.speed) : 0.0;
    _speedKmh = min(300.0, speed * 3.6);
    _updateCourse(position, current, speed);
    final previous = state;
    final previousFixId = previous?.fixId;
    final arrivalOffset =
        (previous?.remainingSeconds ?? 0) * Duration.microsecondsPerSecond;
    final arrivalMinute =
        (position.timestamp.microsecondsSinceEpoch + arrivalOffset) ~/
        Duration.microsecondsPerMinute;
    final unchangedStop =
        previous != null &&
        previousFixId != null &&
        (previousFixId + arrivalOffset) ~/ Duration.microsecondsPerMinute ==
            arrivalMinute &&
        !previous.locationUncertain &&
        previous.cursorForecast == null &&
        previous.speedKmh == 0 &&
        _speedKmh == 0 &&
        previousPoint == current &&
        previous.heading == (_course ?? 0) &&
        _signalTracker == null &&
        previous.brakeLightIntensity == _brakeLights.intensity &&
        previous.headlightReach == _headlight.multiplier;
    if (!unchangedStop) {
      _publishPosition(current, fromFix: true, signalSample: position);
    }

    final nav = state;
    if (nav == null) return;
    if (nav.hasArrived) {
      _arrivalTimer ??= Timer(const Duration(seconds: 3), stop);
      return;
    }
    _arrivalTimer?.cancel();
    _arrivalTimer = null;

    final retryAfter = _retryAfter;
    final lastRerouteOrigin = _lastRerouteOrigin;
    if (nav.isSnapped && !_recalculating) {
      _lastRerouteOrigin = null;
      _retryAfter = null;
      _rerouteFailed = false;
    }
    if (nav.isOffRoute &&
        !_recalculating &&
        (retryAfter == null || !DateTime.now().isBefore(retryAfter)) &&
        (lastRerouteOrigin == null ||
            navDistanceM(lastRerouteOrigin, current) >= 40)) {
      unawaited(_recalculate(current));
    }
  }

  void _armLocationSignalTimeout() {
    _signalTimer?.cancel();
    _signalTimer = Timer(
      LocationAccuracyPolicy.acquisitionTimeout,
      _suspendLocationGuidance,
    );
  }

  void _suspendLocationGuidance() {
    if (_locationUncertain) return;
    _locationUncertain = true;
    _locationRevision++;
    _arrivalTimer?.cancel();
    _arrivalTimer = null;
    _webRouteCancellation?.cancel();
    _cursorForecast = null;
    _cursorFixId = null;
    _headingOrigin = null;
    _speedKmh = 0;
    _forecastSpeedMps = 0;
    if (_lastPosition case final position?) _publishPosition(position);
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
    final observedMatch = prepared.match(point, hintSegment: _segmentIndex);
    final offset = observedMatch.distanceFromRoute;
    final coarse = _positionAccuracy > LocationAccuracyPolicy.navigationStart;
    _snapped =
        !coarse && offset <= (_snapped ? _snapExitMeters : _snapEnterMeters);
    final approach = _departureApproach;
    if (approach != null &&
        (_snapped ||
            approach.match(point).distanceFromRoute > _offRouteMeters)) {
      _departureApproach = null;
    }
    final approaching = _departureApproach != null;
    // The departure corridor only classifies fixes before the driver joins.
    // Keep the GPS marker honest and leave the driving route untrimmed.
    final match = coarse
        ? _confirmedMatch ?? prepared.match(prepared.points.first)
        : approaching
        ? prepared.match(prepared.points.first)
        : observedMatch;
    if (!coarse && (_snapped || approaching || _confirmedMatch == null)) {
      _confirmedMatch = match;
    }
    _segmentIndex = match.segment;
    final offRoute =
        !approaching &&
        offset >
            (coarse ? _positionAccuracy + _offRouteMeters : _offRouteMeters);
    if (_snapped && !_recalculating) _rerouteFailed = false;
    if (kIsWeb &&
        (!fromFix ||
            state?.isSnapped != _snapped ||
            state?.isOffRoute != offRoute ||
            (state?.distanceToRouteStart != null) != approaching)) {
      debugPrint(
        '[ParkTrackRoute] match: offsetM=${offset.round()}, '
        'segment=${observedMatch.segment}, snapped=$_snapped, '
        'approaching=$approaching, offRoute=$offRoute',
      );
    }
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

    final nextTurn = approaching ? null : prepared.nextTurn(match);
    final lanes = nextTurn != null && _snapped && !_recalculating
        ? _laneIndex?.forTurn(remaining, nextTurn.distanceMeters)
        : null;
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
    final signal = _recalculating || approaching ? null : _signalCommand;
    state = NavigationData(
      zoneId: _zoneId,
      route: _route,
      lines: prepared.remainingLines(match),
      routeMatch: match,
      preparedRoute: prepared,
      cursorForecast: _cursorForecast,
      fixId: _cursorFixId,
      brakeLightIntensity: _brakeLights.intensity,
      headlightReach: _headlight.multiplier,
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
      isNearDestination:
          !coarse &&
          !approaching &&
          navDistanceM(point, prepared.points.last) < 30,
      nextTurn: nextTurn,
      laneGuidance: lanes ?? const [],
      isOffRoute: offRoute,
      isRecalculating: _recalculating,
      rerouteFailed: _rerouteFailed,
      locationUncertain: _locationUncertain,
      distanceToRouteStart: approaching
          ? navDistanceM(point, prepared.points.first)
          : null,
    );
  }

  Future<void> _recalculate(Point from) async {
    if (_recalculating || _locationUncertain || _manualRouteRequest != null) {
      return;
    }
    final generation = _navigationGeneration;
    final locationRevision = _locationRevision;
    final destination = _destination;
    if (destination == null) return;
    _lastRerouteOrigin = from;
    _recalculating = true;
    _rerouteFailed = false;
    try {
      _publishPosition(from);
      if (kDebugMode) {
        final source = ref
            .read(preferredLocationServiceProvider)
            .acceptedSource;
        final fix = _lastFixAt;
        debugPrint(
          '[ParkTrackRoute] reroute start trigger=off_route source=$source '
          'accuracyM=${_positionAccuracy.round()} '
          'ageMs=${fix == null ? null : DateTime.now().difference(fix).inMilliseconds}',
        );
      }
      final route = await requestRoute(
        from,
        destination,
      ).timeout(const Duration(seconds: 16));
      if (generation != _navigationGeneration ||
          locationRevision != _locationRevision) {
        return;
      }
      if (state?.isOffRoute != true) return;
      if (route == null || !PreparedRoute(route.points).isValid) {
        throw const FormatException('Invalid reroute geometry');
      }
      _setRoute(
        route.points,
        route.durationSeconds,
        route.distanceMeters,
        route.traffic,
        firstUTurnIndex: route.firstUTurnIndex,
        firstUTurnRight: route.firstUTurnRight,
        outgoingStreetNames: route.outgoingStreetNames,
        routeLaneSigns: route.routeLaneSigns,
        signalTopology: route.signalTopology,
        requestedOrigin: route.requestedOrigin,
        maneuverPositions: route.maneuverPositions,
      );
      if (kIsWeb) {
        debugPrint(
          '[ParkTrackRoute] reroute accepted: vertices=${route.points.length}, '
          'namedManeuvers=${route.outgoingStreetNames.length}, trafficEdges=${route.traffic.length}',
        );
      }
    } catch (error) {
      if (generation == _navigationGeneration &&
          locationRevision == _locationRevision &&
          state?.isOffRoute == true) {
        _rerouteFailed = true;
        if (kDebugMode) {
          final failure = AppFailure.from(
            error,
            fallback: AppFailureKind.routeLoad,
          );
          debugPrint(
            '[ParkTrackRoute] reroute failed type=${error.runtimeType} '
            'category=${failure.kind.name} status=${failure.statusCode} route=preserved',
          );
        }
      }
    } finally {
      if (generation == _navigationGeneration) {
        _retryAfter = DateTime.now().add(const Duration(seconds: 5));
        _recalculating = false;
        _publishPosition(_lastPosition ?? from);
      }
    }
  }

  @protected
  Future<YandexRoute?> requestRoute(Point from, Point to) async {
    if (kIsWeb) {
      final cancellation = YandexWebRouteCancellation();
      _webRouteCancellation = cancellation;
      try {
        return await requestYandexWebRoute(
          fromLatitude: from.latitude,
          fromLongitude: from.longitude,
          toLatitude: to.latitude,
          toLongitude: to.longitude,
          cancellation: cancellation,
        ).timeout(
          const Duration(seconds: 15),
          onTimeout: () {
            cancellation.cancel();
            throw TimeoutException('Web rerouting timed out');
          },
        );
      } finally {
        if (identical(_webRouteCancellation, cancellation)) {
          _webRouteCancellation = null;
        }
      }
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
      return YandexRoute.fromDrivingResult(result);
    } finally {
      if (identical(_drivingSession, request.session)) {
        _drivingSession = null;
        try {
          await request.session.close().timeout(const Duration(seconds: 1));
        } catch (_) {
          // Closing the completed native session cannot change the result.
        }
      }
    }
  }
}

final navigationProvider =
    NotifierProvider<NavigationNotifier, NavigationData?>(
      NavigationNotifier.new,
    );
