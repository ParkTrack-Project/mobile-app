import 'dart:async';
import 'package:flutter/foundation.dart'
    show debugPrint, kDebugMode, kIsWeb, protected, ValueListenable;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:geolocator/geolocator.dart';
import 'package:yandex_mapkit/yandex_mapkit.dart';
import '../../core/utils/nav_math.dart';
import '../../core/utils/navigation_movement.dart';
import '../../core/utils/navigation_route_matching.dart';
import '../../core/utils/navigation_visual_motion.dart';
import '../../core/services/yandex_web_route.dart';
import '../../core/services/preferred_location_service.dart';
import '../../core/services/navigation_trace.dart';
import '../../core/network/api_exception.dart';
import 'app_providers.dart';

class NavigationData {
  final int zoneId;
  final List<Point> route;
  final double remainingMeters;
  final double confirmedProgressMeters;
  final double sessionTravelledMeters;
  final int remainingSeconds;
  final double speedKmh;
  final NavigationMovement movement;
  final bool speedAvailable;
  final NavTurn? nextTurn;
  final bool isOffRoute;
  final bool isRecalculating;
  final bool rerouteFailed;
  final bool locationUncertain;
  final bool positionRecovered;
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

  const NavigationData({
    required this.zoneId,
    required this.route,
    required this.remainingMeters,
    this.confirmedProgressMeters = 0,
    this.sessionTravelledMeters = 0,
    required this.remainingSeconds,
    required this.speedKmh,
    this.movement = const NavigationMovement(),
    this.speedAvailable = true,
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
    this.nextTurn,
    this.isOffRoute = false,
    this.isRecalculating = false,
    this.rerouteFailed = false,
    this.locationUncertain = false,
    this.positionRecovered = false,
    this.distanceToRouteStart,
  });

  bool get hasArrived => isNearDestination && remainingMeters < 30;

  NavigationPoseMotion poseMotionFrom(
    NavigationData? previous,
    NavigationPose? displayed, {
    required bool suspended,
  }) {
    final sameRoute = identical(previous?.route, route);
    final target = (
      point: currentPosition,
      match: isSnapped ? routeMatch : null,
    );
    if (positionRecovered) {
      return NavigationPoseMotion(
        start: target,
        target: target,
        route: isSnapped ? preparedRoute : null,
        policy: NavigationMotionPolicy.snap,
        forecast: null,
      );
    }
    final start = displayed == null
        ? target
        : (point: displayed.point, match: sameRoute ? displayed.match : null);
    final policy = NavigationMotionPolicy.forFix(
      fixTime: fixId ?? previous?.fixId,
      previousFixTime: sameRoute && previous?.fixId != fixId
          ? previous?.fixId
          : null,
      distanceMeters: navDistanceM(start.point, target.point),
      speedKmh: speedKmh,
      stationary: movement.stationary,
      sameRoute: !suspended,
      matchedPath: start.match != null && target.match != null,
    );
    final hold =
        sameRoute &&
        (start.match == null) == (target.match == null) &&
        (start.match == null ||
            (preparedRoute!.progressAt(start.match!) -
                        preparedRoute!.progressAt(target.match!))
                    .abs() <=
                3) &&
        policy.jitterMeters > navDistanceM(start.point, target.point);
    final previousMatch = sameRoute ? previous?.routeMatch : null;
    final correctingBackward =
        previousMatch != null &&
        target.match != null &&
        preparedRoute!.progressAt(target.match!) <
            preparedRoute!.progressAt(previousMatch) - 1;
    return NavigationPoseMotion(
      start: start,
      target: hold ? start : target,
      route: isSnapped ? preparedRoute : null,
      policy: policy,
      forecast: hold || isRecalculating || correctingBackward
          ? null
          : cursorForecast,
    );
  }

  List<Point> advancedAlongRouteFrom(NavigationData? previous) {
    final from = previous?.routeMatch;
    final to = routeMatch;
    if (previous == null ||
        from == null ||
        to == null ||
        !identical(route, previous.route) ||
        !previous.isSnapped ||
        !isSnapped ||
        preparedRoute == null) {
      return const [];
    }
    final index = preparedRoute!;
    final delta = (index.progressAt(to) - index.progressAt(from)).abs();
    final chord = navDistanceM(from.projectedPoint, to.projectedPoint);
    return delta == 0 || delta > 25 + 2.5 * chord
        ? const []
        : index.pathBetweenMatches(from, to);
  }
}

double navigationSessionProgress(NavigationData nav) {
  final total = nav.sessionTravelledMeters + nav.remainingMeters;
  return total <= 0
      ? 0
      : (nav.sessionTravelledMeters / total).clamp(0, 1).toDouble();
}

class NavigationNotifier extends Notifier<NavigationData?> {
  static const _snapEnterMeters = NavigationRoutePolicy.snapDistanceMeters;
  static const _snapExitMeters = NavigationRoutePolicy.snapHysteresisMeters;
  static const _offRouteMeters = NavigationRoutePolicy.rerouteDistanceMeters;

  StreamSubscription<Position>? _sub;
  ValueListenable<bool>? _referenceQuarantine;
  DateTime? _arrivalCandidateAt;
  Timer? _signalTimer;
  Timer? _speedExpiry;
  DrivingSession? _drivingSession;
  YandexWebRouteCancellation? _webRouteCancellation;

  var _routeMatcher = NavigationRouteMatcher();
  RouteObservation? _routeObservation;
  DateTime? _deviationSince;
  double _totalSeconds = 0;
  double _totalMeters = 0;
  double _sessionTravelledMeters = 0;
  double _routeProgressAccounted = 0;
  List<Point> _route = [];
  PreparedRoute? _preparedRoute;
  PreparedRoute? _departureApproach;
  Point? _destination;
  int _zoneId = 0;
  int _navigationGeneration = 0;
  bool completedByArrival = false;
  bool _snapped = false;
  bool _recalculating = false;
  bool _locationUncertain = false;
  double _positionAccuracy = 0;
  RouteMatch? _confirmedMatch;
  bool _rerouteFailed = false;
  int _seenRecoveryRevision = 0;
  bool _positionRecovered = false;
  int _locationRevision = 0;
  DateTime? _retryAfter;
  Point? _lastRerouteOrigin;
  ({Point origin, double? course})? _unjoinedReroute;
  final _movementEstimator = NavigationMovementEstimator();
  NavigationMovement _movement = const NavigationMovement();
  Position? _movementFix;
  String? _lastMovementSource;
  DateTime _now() => ref.read(navigationClockProvider)();
  double? _course;
  double? _pendingRerouteAzimuth;
  Point? _lastPosition;
  DateTime? _lastFixAt;
  double _speedKmh = 0;
  double _forecastSpeedMps = 0;
  CursorForecast? _cursorForecast;
  int? _cursorFixId;
  int? _firstUTurnIndex;
  bool? _firstUTurnRight;
  List<double> _maneuverPositions = const [];

  @override
  NavigationData? build() {
    ref.onDispose(_disposeResources);
    return null;
  }

  Future<void> startNavigation({
    required int zoneId,
    required List<Point> route,
    List<RouteTraffic> traffic = const [],
    List<double> maneuverPositions = const [],
    int? firstUTurnIndex,
    bool? firstUTurnRight,
    required Point initialPosition,
    DateTime? initialFixAt,
    double initialAccuracy = 0,
    Point? requestedOrigin,
    required double totalSeconds,
    required double totalMeters,
    required double destLat,
    required double destLon,
  }) async {
    final generation = ++_navigationGeneration;
    completedByArrival = false;
    _signalTimer?.cancel();
    _speedExpiry?.cancel();
    _arrivalCandidateAt = null;
    final subscription = _sub;
    _sub = null;
    _referenceQuarantine?.removeListener(_onLocationReliability);
    _referenceQuarantine = null;
    final session = _drivingSession;
    _drivingSession = null;
    _webRouteCancellation?.cancel();
    _webRouteCancellation = null;
    if (session != null) unawaited(session.close());
    await subscription?.cancel();
    if (generation != _navigationGeneration) return;

    _destination = Point(latitude: destLat, longitude: destLon);
    _zoneId = zoneId;
    _movementEstimator.reset();
    _movement = const NavigationMovement();
    _movementFix = null;
    _lastMovementSource = null;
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
    _seenRecoveryRevision = ref
        .read(preferredLocationServiceProvider)
        .recoveryRevision;
    _positionRecovered = false;
    _sessionTravelledMeters = 0;
    _routeProgressAccounted = 0;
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
      maneuverPositions: maneuverPositions,
      requestedOrigin: requestedOrigin,
    );
    _publishPosition(initialPosition);
    _armLocationSignalTimeout();
    if (kIsWeb) {
      debugPrint(
        '[ParkTrackRoute] start: vertices=${route.length}, '
        'maneuvers=${maneuverPositions.length}, trafficEdges=${traffic.length}, '
        'providerDeparture=${requestedOrigin != null}, '
        'fixAgeMs=${initialFixAt == null ? null : DateTime.now().difference(initialFixAt).inMilliseconds}',
      );
    }

    String? lastLocationError;
    final service = ref.read(preferredLocationServiceProvider);
    _referenceQuarantine = service.referenceQuarantine
      ..addListener(_onLocationReliability);
    _onLocationReliability();
    _sub = service.watchCurrentPosition().listen(
      _onPosition,
      onError: (Object error) {
        if (kIsWeb && lastLocationError != error.toString()) {
          lastLocationError = error.toString();
          debugPrint('[ParkTrackRoute] location stream: $lastLocationError');
        }
      },
    );
  }

  void stop({bool arrived = false}) {
    completedByArrival = arrived;
    _disposeResources();
    state = null;
  }

  void _disposeResources() {
    _navigationGeneration++;
    _arrivalCandidateAt = null;
    _signalTimer?.cancel();
    _speedExpiry?.cancel();
    _signalTimer = null;
    _sub?.cancel();
    _sub = null;
    _referenceQuarantine?.removeListener(_onLocationReliability);
    _referenceQuarantine = null;
    _drivingSession?.close();
    _drivingSession = null;
    _webRouteCancellation?.cancel();
    _webRouteCancellation = null;
    _route = const [];
    _preparedRoute = null;
    _departureApproach = null;
    _maneuverPositions = const [];
    _cursorForecast = null;
  }

  void _setRoute(
    List<Point> points,
    double seconds,
    double meters,
    List<RouteTraffic> traffic, {
    int? firstUTurnIndex,
    bool? firstUTurnRight,
    required List<double> maneuverPositions,
    Point? requestedOrigin,
    String change = 'start',
  }) {
    if (change != 'start') _accountConfirmedProgress();
    _firstUTurnIndex = firstUTurnIndex;
    _firstUTurnRight = firstUTurnRight;
    _maneuverPositions = maneuverPositions;
    final prepared = PreparedRoute(
      points,
      traffic: traffic,
      firstUTurnIndex: firstUTurnIndex,
      firstUTurnRight: firstUTurnRight,
      maneuverPositions: maneuverPositions,
    );
    _route = prepared.points;
    _preparedRoute = prepared;
    _confirmedMatch = null;
    _routeProgressAccounted = 0;
    _routeMatcher = NavigationRouteMatcher();
    _routeObservation = null;
    _deviationSince = null;
    _unjoinedReroute = null;
    final origin = requestedOrigin;
    _departureApproach =
        origin != null &&
            prepared.isValid &&
            navDistanceM(origin, points.first) > _snapExitMeters
        ? PreparedRoute([origin, points.first])
        : null;
    _totalMeters = meters > 0 ? meters : prepared.totalDistance;
    _totalSeconds = seconds > 0 ? seconds : _totalMeters / 10;
    _cursorForecast = null;
    _cursorFixId = null;
    _movementEstimator.routeChanged();
  }

  void _accountConfirmedProgress() {
    final prepared = _preparedRoute;
    final match = _confirmedMatch;
    if (prepared == null || match == null || !prepared.isValid) return;
    final progress = prepared
        .progressAt(match)
        .clamp(0, prepared.totalDistance);
    if (progress <= _routeProgressAccounted) return;
    _sessionTravelledMeters += progress - _routeProgressAccounted;
    _routeProgressAccounted = progress.toDouble();
  }

  void setRouteMetadata(
    List<Point> route,
    List<RouteTraffic> traffic, {
    int? firstUTurnIndex,
    bool? firstUTurnRight,
    List<Point>? equivalentGeometry,
    List<double> maneuverPositions = const [],
  }) {
    final current = _lastPosition;
    if (!identical(state?.route, route) ||
        (traffic.isEmpty &&
            firstUTurnIndex == null &&
            maneuverPositions.isEmpty) ||
        current == null) {
      return;
    }
    if (firstUTurnIndex != null) {
      _firstUTurnIndex = firstUTurnIndex;
      _firstUTurnRight = firstUTurnRight;
    }
    if (equivalentGeometry != null) {
      _routeObservation = null;
      _route = List.unmodifiable(equivalentGeometry);
      _cursorForecast = null;
      _cursorFixId = null;
    }
    if (maneuverPositions.isNotEmpty) _maneuverPositions = maneuverPositions;
    _preparedRoute = PreparedRoute(
      _route,
      traffic: traffic,
      firstUTurnIndex: _firstUTurnIndex,
      firstUTurnRight: _firstUTurnRight,
      maneuverPositions: _maneuverPositions,
    );
    if (equivalentGeometry != null && _preparedRoute!.isValid) {
      _routeMatcher = NavigationRouteMatcher();
      _confirmedMatch = _preparedRoute!.nearestMatch(current);
      _routeMatcher.confirm(
        _confirmedMatch!,
        current,
        _lastFixAt,
        _positionAccuracy,
      );
    }
    _publishPosition(current);
  }

  void _onPosition(Position position) {
    final locationService = ref.read(preferredLocationServiceProvider);
    final recoveryRevision = locationService.recoveryRevision;
    final recovered = recoveryRevision != _seenRecoveryRevision;
    final lastFixAt = _lastFixAt;
    if ((!recovered &&
            lastFixAt != null &&
            !position.timestamp.isAfter(lastFixAt)) ||
        !LocationAccuracyPolicy.isRecent(position, _now())) {
      return;
    }
    if (!LocationAccuracyPolicy.isValid(position)) return;
    if (lastFixAt != null &&
        position.timestamp.difference(lastFixAt) > const Duration(seconds: 3)) {
      _deviationSince = null;
    }
    _lastFixAt = position.timestamp;
    _positionAccuracy = position.accuracy;
    _locationUncertain = false;
    _armLocationSignalTimeout();
    final current = Point(
      latitude: position.latitude,
      longitude: position.longitude,
    );
    final source = locationService.sourceOf(position);
    if (recovered) {
      _seenRecoveryRevision = recoveryRevision;
      _locationRevision++;
      _routeMatcher = NavigationRouteMatcher();
      _routeObservation = null;
      _confirmedMatch = null;
      _movementEstimator.reset();
      _movement = const NavigationMovement();
      _movementFix = null;
      _course = null;
      _cursorForecast = null;
      _departureApproach = null;
      _deviationSince = null;
      _lastMovementSource = null;
      _lastRerouteOrigin = null;
      _retryAfter = null;
      _unjoinedReroute = null;
      _positionRecovered = true;
      NavigationTrace.sink?.call('navigation', {
        'state': 'location_recovered',
        'recoveryRevision': recoveryRevision,
      }, false);
    }
    final switchedOnRoute =
        state?.isSnapped == true &&
        _lastMovementSource != null &&
        _lastMovementSource != source;
    _lastMovementSource = source;
    _lastPosition = current;
    _movementFix = position;
    _publishPosition(current, fromFix: true);
    _speedExpiry?.cancel();
    _speedExpiry = Timer(const Duration(milliseconds: 2800), () {
      _movement = const NavigationMovement();
      _speedKmh = 0;
      _cursorForecast = null;
      _publishPosition(current);
    });

    final nav = state;
    if (nav == null) return;
    if (nav.hasArrived &&
        position.accuracy <= 30 &&
        _now().difference(position.timestamp) <= const Duration(seconds: 3)) {
      final first = _arrivalCandidateAt ??= position.timestamp;
      final elapsed = position.timestamp.difference(first);
      if (elapsed > const Duration(seconds: 4)) {
        _arrivalCandidateAt = position.timestamp;
      } else if (elapsed >= const Duration(milliseconds: 600)) {
        stop(arrived: true);
      }
      return;
    }
    _arrivalCandidateAt = null;

    final retryAfter = _retryAfter;
    final lastRerouteOrigin = _lastRerouteOrigin;
    if (nav.isSnapped && !_recalculating) {
      _lastRerouteOrigin = null;
      _retryAfter = null;
      _rerouteFailed = false;
    }
    if (!nav.isOffRoute || switchedOnRoute) {
      _deviationSince = null;
      return;
    }
    final deviationSince = _deviationSince ??= position.timestamp;
    final unjoined = _unjoinedReroute;
    if (unjoined != null) {
      final travel = navDistanceM(unjoined.origin, current);
      final course = _movement.heading;
      final originalCourse = unjoined.course;
      final changedDirection =
          course != null &&
          originalCourse != null &&
          (_movement.speedMps ?? 0) >= 1.5 &&
          ((course - originalCourse + 540) % 360 - 180).abs() >= 65;
      // Repeatedly asking for a road entry from the same unjoined approach
      // tends to return the same road. Retry as the approach itself changes.
      if (travel < _offRouteMeters &&
          !(changedDirection && travel > _offRouteMeters + position.accuracy)) {
        return;
      }
    }
    if (position.timestamp.difference(deviationSince) >=
            const Duration(milliseconds: 600) &&
        !_recalculating &&
        (retryAfter == null || !_now().isBefore(retryAfter)) &&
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
    _arrivalCandidateAt = null;
    _webRouteCancellation?.cancel();
    _cursorForecast = null;
    _cursorFixId = null;
    _speedExpiry?.cancel();
    _movementEstimator.reset();
    _movement = const NavigationMovement();
    _movementFix = null;
    _speedKmh = 0;
    _forecastSpeedMps = 0;
    if (_lastPosition case final position?) _publishPosition(position);
  }

  void _onLocationReliability() {
    if (ref.read(preferredLocationServiceProvider).quarantinedReference) {
      _suspendLocationGuidance();
    }
  }

  void _publishPosition(Point point, {bool fromFix = false}) {
    final prepared = _preparedRoute;
    if (prepared == null || !prepared.isValid) return;
    final freshObservation = fromFix || _routeObservation == null;
    final observation = freshObservation
        ? _routeObservation = _routeMatcher.observe(
            prepared,
            point,
            time: _lastFixAt,
            accuracy: _positionAccuracy,
            fix: fromFix ? _movementFix : null,
            estimatedSpeed: _movement.speedMps,
          )
        : _routeObservation!;
    final observedMatch = observation.match;
    final offset = observedMatch.distanceFromRoute;
    final coarse = _positionAccuracy > LocationAccuracyPolicy.navigationStart;
    if (_unjoinedReroute != null &&
        !coarse &&
        !observation.pendingRematch &&
        offset <= 20 &&
        prepared.progressAt(observedMatch) >= 12) {
      _unjoinedReroute = null;
    }
    _snapped = coarse
        ? false
        : offset <= _snapEnterMeters
        ? true
        : offset <= _snapExitMeters
        ? _snapped
        : false;
    final approach = _departureApproach;
    if (approach != null &&
        (_snapped ||
            approach.match(point).distanceFromRoute >
                _offRouteMeters + _positionAccuracy)) {
      _departureApproach = null;
    }
    final approaching = _departureApproach != null;
    // The departure corridor only classifies fixes before the driver joins.
    // Keep the GPS marker honest and leave the driving route untrimmed.
    final match = _snapped
        ? observedMatch
        : _confirmedMatch ?? prepared.matchAtProgress(0, hintSegment: 0);
    if (_snapped && freshObservation) {
      _confirmedMatch = match;
      _routeMatcher.confirm(match, point, _lastFixAt, _positionAccuracy);
      _accountConfirmedProgress();
    }
    final offRoute =
        !approaching &&
        !coarse &&
        !_locationUncertain &&
        !observation.pendingRematch &&
        observation.routeOffset > _offRouteMeters;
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
      final fix = _movementFix!;
      _movement = _movementEstimator.update(
        fix,
        point,
        source: ref.read(preferredLocationServiceProvider).sourceOf(fix),
        progress: _snapped ? prepared.totalDistance - remaining : null,
      );
      _speedKmh = (_movement.speedMps ?? 0) * 3.6;
      _course = _movement.heading ?? _course;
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

    state = NavigationData(
      zoneId: _zoneId,
      route: _route,
      lines: prepared.remainingLines(match),
      routeMatch: match,
      preparedRoute: prepared,
      cursorForecast: _cursorForecast,
      fixId: _cursorFixId,
      remainingMeters: remaining,
      confirmedProgressMeters: _confirmedMatch == null
          ? 0
          : prepared.totalDistance -
                prepared.remainingDistance(_confirmedMatch!),
      sessionTravelledMeters: _sessionTravelledMeters,
      remainingSeconds: (_totalSeconds * fraction).round(),
      speedKmh: _speedKmh,
      speedAvailable: _movement.speedMps != null,
      movement: _movement,
      currentPosition: _snapped ? match.projectedPoint : point,
      heading: _course ?? 0,
      hasMoved: _course != null,
      isSnapped: _snapped,
      isNearDestination:
          !coarse &&
          !approaching &&
          navDistanceM(point, _destination ?? prepared.points.last) < 30,
      nextTurn: approaching ? null : prepared.nextTurn(match),
      isOffRoute: offRoute,
      isRecalculating: _recalculating,
      rerouteFailed: _rerouteFailed,
      locationUncertain: _locationUncertain,
      positionRecovered: _positionRecovered,
      distanceToRouteStart: approaching
          ? navDistanceM(point, prepared.points.first)
          : null,
    );
    _positionRecovered = false;
    NavigationTrace.sink?.call('navigation', {
      'state': _locationUncertain ? 'degraded' : 'guiding',
      'speedKmh': _movement.speedMps == null ? null : _speedKmh,
      'stationary': _movement.stationary,
      'latitude': state!.currentPosition.latitude,
      'longitude': state!.currentPosition.longitude,
      'confirmedMeters': state!.confirmedProgressMeters,
    }, false);
  }

  Future<void> _recalculate(Point from) async {
    if (_recalculating || _locationUncertain) return;
    final generation = _navigationGeneration;
    final locationRevision = _locationRevision;
    final destination = _destination;
    if (destination == null) return;
    _lastRerouteOrigin = from;
    final requestCourse = _movement.stationary
        ? null
        : _movement.heading ?? _course;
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
          'ageMs=${fix == null ? null : _now().difference(fix).inMilliseconds}',
        );
      }
      _pendingRerouteAzimuth = requestCourse;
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
        maneuverPositions: route.maneuverPositions,
        requestedOrigin: route.requestedOrigin ?? from,
        change: 'reroute',
      );
      _unjoinedReroute = (origin: from, course: requestCourse);
      if (kIsWeb) {
        debugPrint(
          '[ParkTrackRoute] reroute accepted: vertices=${route.points.length}, '
          'maneuvers=${route.maneuverPositions.length}, trafficEdges=${route.traffic.length}',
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
      _pendingRerouteAzimuth = null;
      if (generation == _navigationGeneration) {
        _retryAfter = _now().add(const Duration(seconds: 1));
        _recalculating = false;
        _publishPosition(_lastPosition ?? from);
      }
    }
  }

  @protected
  Future<YandexRoute?> requestRoute(Point from, Point to) async {
    final initialAzimuth = _pendingRerouteAzimuth;
    if (kIsWeb) {
      final cancellation = YandexWebRouteCancellation();
      _webRouteCancellation = cancellation;
      try {
        return await requestYandexWebRoute(
          fromLatitude: from.latitude,
          fromLongitude: from.longitude,
          toLatitude: to.latitude,
          toLongitude: to.longitude,
          heading: initialAzimuth,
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
      drivingOptions: DrivingOptions(
        routesCount: 1,
        initialAzimuth: initialAzimuth,
      ),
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

final navigationClockProvider = Provider<DateTime Function()>(
  (ref) => DateTime.now,
);

final navigationRerouteRequestProvider =
    Provider<Future<YandexRoute?> Function(Point, Point)?>((ref) => null);
