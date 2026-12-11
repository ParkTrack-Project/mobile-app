import 'dart:async';
import 'package:flutter/foundation.dart'
    show debugPrint, kDebugMode, kIsWeb, protected, ValueListenable;
import 'package:flutter/services.dart' show PlatformException;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:geolocator/geolocator.dart';
import 'package:yandex_mapkit/yandex_mapkit.dart';
import '../../core/utils/nav_math.dart';
import '../../core/utils/brake_light_controller.dart';
import '../../core/utils/headlight_reach.dart';
import '../../core/utils/navigation_lanes.dart';
import '../../core/utils/maneuver_signal.dart';
import '../../core/utils/navigation_movement.dart';
import '../../core/utils/navigation_route_matching.dart';
import '../../core/utils/navigation_visual_motion.dart';
import '../../core/services/yandex_web_route.dart';
import '../../core/services/preferred_location_service.dart';
import '../../core/services/navigation_trace.dart';
import '../../core/network/api_exception.dart';
import 'app_providers.dart';

/// Context supplied to a reroute request while guidance is active.
///
/// The legacy two-point callback remains supported for tests and integrations
/// that do not expose directional routing. Native Yandex MapKit and the OSRM
/// Web fallback consume [lastReliableHeading]; Yandex Web APIs currently do
/// not expose a documented departure-heading parameter.
class NavigationRerouteContext {
  const NavigationRerouteContext({
    required this.origin,
    required this.destination,
    required this.currentHeading,
    required this.lastReliableHeading,
    required this.matchedSegment,
    required this.confirmedProgressMeters,
  });

  final Point origin;
  final Point destination;
  final double? currentHeading;
  final double? lastReliableHeading;
  final int? matchedSegment;
  final double confirmedProgressMeters;

  double? get appliedHeading => currentHeading ?? lastReliableHeading;
}

typedef NavigationRerouteRequest =
    Future<YandexRoute?> Function(NavigationRerouteContext context);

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
  final List<NavigationLane> laneGuidance;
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
  final double brakeLightIntensity;
  final double headlightReach;
  final ({String key, String side})? maneuverSignal;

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
    this.brakeLightIntensity = 0,
    this.headlightReach = 1,
    this.maneuverSignal,
    this.nextTurn,
    this.laneGuidance = const [],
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
  final _brakeLights = BrakeLightController();
  final _headlight = HeadlightReach();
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
  Object? _manualRouteRequest;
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
  double? _course;
  double? _pendingRerouteAzimuth;
  Point? _lastPosition;
  DateTime? _lastFixAt;
  DateTime _now() => ref.read(navigationClockProvider)();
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
    List<SignalIntersection> signalTopology = const [],
    required double totalSeconds,
    required double totalMeters,
    required double destLat,
    required double destLon,
    List<RouteLaneSign> routeLaneSigns = const [],
    Map<double, String> outgoingStreetNames = const {},
  }) async {
    final generation = ++_navigationGeneration;
    completedByArrival = false;
    _signalTimer?.cancel();
    _speedExpiry?.cancel();
    _arrivalCandidateAt = null;
    _brakeLights.reset();
    _headlight.reset();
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
      outgoingStreetNames: outgoingStreetNames,
      routeLaneSigns: routeLaneSigns,
      requestedOrigin: requestedOrigin,
      maneuverPositions: maneuverPositions,
      signalTopology: signalTopology,
    );
    _publishPosition(initialPosition);
    _armLocationSignalTimeout();
    if (kIsWeb) {
      debugPrint(
        '[ParkTrackRoute] start: vertices=${route.length}, '
        'namedManeuvers=${outgoingStreetNames.length}, trafficEdges=${traffic.length}, '
        'providerDeparture=${requestedOrigin != null}, '
        'fixAgeMs=${initialFixAt == null ? null : _now().difference(initialFixAt).inMilliseconds}',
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
    NavigationTrace.sink?.call('navigation', {
      'state': arrived ? 'arrived' : 'stopped',
    }, false);
    _disposeResources();
    state = null;
  }

  void _disposeResources() {
    _navigationGeneration++;
    _manualRouteRequest = null;
    _arrivalCandidateAt = null;
    _signalTimer?.cancel();
    _speedExpiry?.cancel();
    _signalTimer = null;
    _brakeLights.reset();
    _headlight.reset();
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
    _cursorForecast = null;
    _maneuverPositions = const [];
    _outgoingStreetNames = const {};
    _routeLaneSigns = const [];
    _laneIndex = null;
    _signalTracker = null;
  }

  Point? get destination => _destination;

  double? get routingHeading =>
      (_movement.stationary ? null : _movement.heading) ?? _course;

  Object? beginAlternativeRequest() {
    if (state == null || _recalculating || _manualRouteRequest != null) {
      return null;
    }
    return _manualRouteRequest = Object();
  }

  void finishAlternativeRequest(Object token) {
    if (identical(_manualRouteRequest, token)) _manualRouteRequest = null;
  }

  bool replaceGuidedRoute(
    YandexRoute route,
    Position fix, {
    ({int zoneId, Point point})? parkingDestination,
  }) {
    if (state == null ||
        _locationUncertain ||
        !route.hasValidGeometry ||
        !identical(
          ref.read(preferredLocationServiceProvider).recentAcceptedPosition,
          fix,
        )) {
      return false;
    }
    if (_recalculating) {
      _navigationGeneration++;
      _recalculating = false;
      _pendingRerouteAzimuth = null;
      _webRouteCancellation?.cancel();
      final session = _drivingSession;
      _drivingSession = null;
      if (session != null) {
        unawaited(session.close().onError<PlatformException>((_, _) {}));
      }
    }
    if (parkingDestination != null) {
      _destination = parkingDestination.point;
      _zoneId = parkingDestination.zoneId;
    }
    _arrivalCandidateAt = null;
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
      signalTopology: route.signalTopology,
      requestedOrigin: route.requestedOrigin,
      outgoingStreetNames: route.outgoingStreetNames,
      routeLaneSigns: route.routeLaneSigns,
      change: parkingDestination == null ? 'selection' : 'parking_replacement',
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
    Point? requestedOrigin,
    required List<double> maneuverPositions,
    required List<SignalIntersection> signalTopology,
    String change = 'start',
  }) {
    if (change != 'start') _accountConfirmedProgress();
    final destination = _destination;
    NavigationTrace.sink?.call('route', {
      'operation': 'guidance',
      'status': 'installed',
      'reason': change,
      'geometry': [
        for (final p in points) [p.latitude, p.longitude],
      ],
      'traffic': [for (final edge in traffic) edge.name],
      'maneuvers': maneuverPositions,
      'duration': seconds,
      'distance': meters,
      'zoneId': _zoneId,
      'destination': destination == null
          ? null
          : [destination.latitude, destination.longitude],
      'requestedOrigin': requestedOrigin == null
          ? null
          : [requestedOrigin.latitude, requestedOrigin.longitude],
      'firstUTurnIndex': firstUTurnIndex,
      'firstUTurnRight': firstUTurnRight,
      'streetNames': [
        for (final entry in outgoingStreetNames.entries)
          [entry.key, entry.value],
      ],
      'lanes': [
        for (final sign in routeLaneSigns)
          [
            sign.position,
            sign.maneuverPosition,
            [
              for (final lane in sign.lanes)
                [
                  [for (final direction in lane.directions) direction.name],
                  lane.use.name,
                ],
            ],
          ],
      ],
    }, false);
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
    _signalTracker = ManeuverSignalTracker(prepared, signalTopology);
    _confirmedMatch = null;
    _routeProgressAccounted = 0;
    _routeMatcher = NavigationRouteMatcher();
    _seenRecoveryRevision = ref
        .read(preferredLocationServiceProvider)
        .recoveryRevision;
    _positionRecovered = false;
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
    Map<double, String>? outgoingStreetNames,
    List<RouteLaneSign>? routeLaneSigns,
    List<SignalIntersection>? signalTopology,
  }) {
    final current = _lastPosition;
    if (!identical(state?.route, route) ||
        (traffic.isEmpty &&
            firstUTurnIndex == null &&
            maneuverPositions.isEmpty &&
            outgoingStreetNames == null &&
            routeLaneSigns == null &&
            signalTopology == null) ||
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
    if (equivalentGeometry != null || signalTopology != null) {
      _signalRouteRevision++;
      _signalTracker = ManeuverSignalTracker(
        prepared,
        signalTopology ?? const [],
      );
    }
    _setLaneSigns(
      prepared,
      routeLaneSigns ??
          (equivalentGeometry == null ? _routeLaneSigns : const []),
    );
    if (equivalentGeometry != null && prepared.isValid) {
      _routeMatcher = NavigationRouteMatcher();
      _confirmedMatch = prepared.nearestMatch(current);
      _routeMatcher.confirm(
        _confirmedMatch!,
        current,
        _lastFixAt,
        _positionAccuracy,
      );
    }
    _publishPosition(current);
  }

  void _setLaneSigns(PreparedRoute route, List<RouteLaneSign> signs) {
    _routeLaneSigns = List.unmodifiable(signs);
    _laneIndex = signs.isEmpty ? null : RouteLaneIndex(route, signs);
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
      _brakeLights.reset();
      _headlight.reset();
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
      _brakeLights.reset();
      _headlight.reset();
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
    _brakeLights.reset();
    _headlight.reset();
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
        preferNativeMeasurements:
            PreferredLocationService.forceFusedLocationEnabled,
      );
      _speedKmh = (_movement.speedMps ?? 0) * 3.6;
      _course = _movement.heading ?? _course;
      _headlight.observe(fix.timestamp, _movement.speedMps);
      _brakeLights.observe(
        time: fix.timestamp,
        speed: _movement.speedMps,
        acceleration: _movement.accelerationMps2,
      );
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
    final lanes =
        nextTurn != null &&
            !_locationUncertain &&
            !_recalculating &&
            _positionAccuracy <= 35 &&
            offset <= 22
        ? _laneIndex?.forTurn(remaining, nextTurn.distanceMeters)
        : null;
    final trace = NavigationTrace.sink;
    final tracker = _signalTracker;
    if (!kIsWeb && tracker != null && !tracker.hasTopology) {
      if (approaching || offRoute) {
        tracker.updateFromManeuver(null, 0);
      } else if (fromFix &&
          _snapped &&
          !observation.pendingRematch &&
          !_recalculating) {
        tracker.updateFromManeuver(
          nextTurn,
          prepared.firstUpcomingManeuverIndex(match),
        );
      }
    } else {
      tracker?.update(
        remaining: remaining,
        speedMps: _movement.speedMps,
        reliableMatch:
            _lastFixAt != null &&
            !_locationUncertain &&
            !_recalculating &&
            _positionAccuracy <= LocationAccuracyPolicy.navigationPreferred &&
            _snapped &&
            !observation.pendingRematch,
        applicable: !approaching && !offRoute,
        trace: trace == null
            ? null
            : (data) => trace('turnSignal', {
                ...data,
                'remainingMeters':
                    data['remainingMeters'] ?? nextTurn?.distanceMeters,
                'routeRevision': _signalRouteRevision,
                'guidanceManeuver': nextTurn?.direction.name,
              }, false),
      );
    }
    final signal = tracker?.command;
    final next = NavigationData(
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
              side: signal.side.name,
            ),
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
      nextTurn: nextTurn,
      laneGuidance: lanes ?? const [],
      isOffRoute: offRoute,
      isRecalculating: _recalculating,
      rerouteFailed: _rerouteFailed,
      locationUncertain: _locationUncertain,
      positionRecovered: _positionRecovered,
      distanceToRouteStart: approaching
          ? navDistanceM(point, prepared.points.first)
          : null,
    );
    state = next;
    _positionRecovered = false;
    NavigationTrace.sink?.call('navigation', {
      'state': next.locationUncertain
          ? 'degraded'
          : next.isRecalculating
          ? 'recalculating'
          : 'guiding',
      'latitude': next.currentPosition.latitude,
      'longitude': next.currentPosition.longitude,
      'confirmedMeters': prepared.totalDistance - remaining,
      'sessionTravelledMeters': _sessionTravelledMeters,
      'remainingMeters': remaining,
      'offsetMeters': offset,
      'matchedMeters': prepared.progressAt(observedMatch),
      'matchedSegment': observedMatch.segment,
      'matchedBearing': prepared.bearingAt(observedMatch),
      'snapped': next.isSnapped,
      'speedKmh': next.speedAvailable ? next.speedKmh : null,
      'acceleration': next.movement.accelerationMps2,
      'heading': next.heading,
      'fixId': next.fixId,
      'offRoute': next.isOffRoute,
      'arrival': next.hasArrived,
      'forecastMps': _forecastSpeedMps,
      'forecastMs': _cursorForecast?.duration.inMilliseconds,
      'forecastTarget': _cursorForecast == null
          ? null
          : [
              _cursorForecast!.path.last.latitude,
              _cursorForecast!.path.last.longitude,
            ],
      'stationary': next.movement.stationary,
      'maneuver': next.nextTurn?.direction.name,
      'maneuverMeters': next.nextTurn?.distanceMeters,
      'signal': next.maneuverSignal?.side,
      'brakes': next.brakeLightIntensity,
      'headlights': next.headlightReach,
      'lanes': next.laneGuidance.length,
      'laneStatus': next.laneGuidance.isNotEmpty
          ? 'visible'
          : _routeLaneSigns.isEmpty
          ? 'provider_data_unavailable'
          : !_snapped || next.locationUncertain
          ? 'match_unreliable'
          : 'no_matching_upcoming_sign',
      'speedLimitStatus': 'provider_units_unverified',
    }, false);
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
    final currentHeading = _movement.stationary ? null : _movement.heading;
    final requestCourse = routingHeading;
    final context = NavigationRerouteContext(
      origin: from,
      destination: destination,
      currentHeading: currentHeading,
      lastReliableHeading: _course,
      matchedSegment: _routeObservation?.match.segment,
      confirmedProgressMeters: _confirmedMatch == null || _preparedRoute == null
          ? 0
          : _preparedRoute!.progressAt(_confirmedMatch!),
    );
    NavigationTrace.sink?.call('route', {
      'operation': 'reroute',
      'status': 'requested',
      'reason': 'sustained_reliable_deviation',
      'offsetMeters': _routeObservation?.routeOffset,
      'deviationMeters': _offRouteMeters,
      'accuracyMeters': _positionAccuracy,
      'snapEntryMeters': _snapEnterMeters,
      'snapExitMeters': _snapExitMeters,
      'unjoinedReroute': _unjoinedReroute != null,
      'latitude': from.latitude,
      'longitude': from.longitude,
      'currentHeading': currentHeading,
      'lastReliableHeading': _course,
      'matchedSegment': context.matchedSegment,
      'confirmedProgressMeters': context.confirmedProgressMeters,
      'directionConstraint': requestCourse,
    }, false);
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
      final contextualRequest = ref.read(navigationRerouteContextProvider);
      final request = ref.read(navigationRerouteRequestProvider);
      _pendingRerouteAzimuth = requestCourse;
      final route =
          await (contextualRequest != null
                  ? contextualRequest(context)
                  : request != null
                  ? request(from, destination)
                  : requestRoute(from, destination))
              .timeout(const Duration(seconds: 16));
      if (generation != _navigationGeneration ||
          locationRevision != _locationRevision) {
        NavigationTrace.sink?.call('route', {
          'operation': 'reroute',
          'status': 'ignored',
          'reason': 'obsolete_request',
        }, false);
        return;
      }
      if (state?.isOffRoute != true) {
        NavigationTrace.sink?.call('route', {
          'operation': 'reroute',
          'status': 'ignored',
          'reason': 'back_on_route',
        }, false);
        return;
      }
      if (route == null || !PreparedRoute(route.points).isValid) {
        throw const FormatException('Invalid reroute geometry');
      }
      NavigationTrace.sink?.call('route', {
        'operation': 'reroute',
        'status': 'response',
        'firstManeuver': route.firstUTurnIndex == null
            ? (route.maneuverPositions.isEmpty
                  ? null
                  : route.maneuverPositions.first)
            : 'u_turn',
        'requestedHeading': requestCourse,
        'providerHeadingApplied': contextualRequest == null,
      }, false);
      _setRoute(
        route.points,
        route.durationSeconds,
        route.distanceMeters,
        route.traffic,
        firstUTurnIndex: route.firstUTurnIndex,
        firstUTurnRight: route.firstUTurnRight,
        outgoingStreetNames: route.outgoingStreetNames,
        routeLaneSigns: route.routeLaneSigns,
        requestedOrigin: route.requestedOrigin ?? from,
        maneuverPositions: route.maneuverPositions,
        signalTopology: route.signalTopology,
        change: 'reroute',
      );
      _unjoinedReroute = (origin: from, course: requestCourse);
      if (kIsWeb) {
        debugPrint(
          '[ParkTrackRoute] reroute accepted: vertices=${route.points.length}, '
          'namedManeuvers=${route.outgoingStreetNames.length}, trafficEdges=${route.traffic.length}',
        );
      }
    } catch (error) {
      NavigationTrace.sink?.call('route', {
        'operation': 'reroute',
        'status': 'failed',
        'failure': AppFailure.from(
          error,
          fallback: AppFailureKind.routeLoad,
        ).kind.name,
      }, false);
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
        _pendingRerouteAzimuth = null;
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

final navigationRerouteContextProvider = Provider<NavigationRerouteRequest?>(
  (ref) => null,
);
