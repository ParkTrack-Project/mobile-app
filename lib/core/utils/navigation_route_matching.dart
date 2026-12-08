import 'dart:math' as math;

import 'package:geolocator/geolocator.dart';
import 'package:yandex_mapkit/yandex_mapkit.dart';

import '../services/navigation_trace.dart';
import 'nav_math.dart';

typedef RouteObservation = ({
  RouteMatch match,
  double routeOffset,
  bool pendingRematch,
});

class NavigationRouteMatcher {
  RouteMatch? _anchor;
  DateTime? _anchorTime;
  Point? _anchorFix;
  double _anchorAccuracy = 0;
  ({RouteMatch match, DateTime first, DateTime last})? _challenger;
  (int, int, String)? _lastDecision;

  RouteObservation observe(
    PreparedRoute route,
    Point point, {
    required DateTime? time,
    required double accuracy,
    Position? fix,
    double? estimatedSpeed,
  }) {
    final previous = _anchor ?? route.matchAtProgress(0, hintSegment: 0);
    final seconds = time == null || _anchorTime == null
        ? 0.0
        : (time.difference(_anchorTime!).inMilliseconds / 1000).clamp(0.0, 5.0);
    final displacement = _anchorFix == null
        ? 0.0
        : navDistanceM(_anchorFix!, point);
    final nativeSpeed = fix?.speed ?? -1;
    final reliableSpeed =
        nativeSpeed >= 0 &&
        nativeSpeed <= 65 &&
        fix!.speedAccuracy.isFinite &&
        fix.speedAccuracy <= math.max(.8, nativeSpeed * .4) &&
        accuracy <= 35;
    final speed = reliableSpeed ? nativeSpeed : estimatedSpeed ?? 0;
    final uncertainty = math.max(accuracy, _anchorAccuracy);
    final reach = _anchor == null
        ? 45.0
        : math.max(
            10.0,
            math.min(20.0, uncertainty) +
                math.max(
                  speed * seconds * 1.5,
                  math.min(displacement, 35 * seconds),
                ),
          );
    final heading =
        reliableSpeed &&
            speed >= 1.2 &&
            fix.heading.isFinite &&
            fix.heading >= 0 &&
            fix.headingAccuracy >= 0 &&
            fix.headingAccuracy <= 45
        ? fix.heading
        : _anchorFix != null && displacement > math.max(3, uncertainty)
        ? navBearingDeg(_anchorFix!, point)
        : null;
    final local = route.matchReachable(
      point,
      previous: previous,
      reach: reach,
      uncertainty: uncertainty,
      heading: heading,
    );

    final turn = heading == null ? null : route.nextTurn(previous);
    if (turn?.direction == TurnDirection.uTurn && heading != null) {
      final progress = route.progressAt(previous);
      final turnProgress = progress + turn!.distanceMeters;
      final directed = route.matchProgressWindow(
        point,
        startMeters: turnProgress - 8,
        endMeters: turnProgress + 220,
        hintSegment: previous.segment,
        heading: heading,
      );
      final directionDelta =
          (route.bearingAt(directed) - heading + 540) % 360 - 180;
      if (directed.distanceFromRoute <= math.max(20, accuracy + 8) &&
          directionDelta.abs() <= 55 &&
          route.progressAt(directed) >= turnProgress + 8) {
        _challenger = null;
        _report(
          route,
          previous,
          local,
          directed,
          reach,
          'u_turn_outgoing_direction',
        );
        return (
          match: directed,
          routeOffset: directed.distanceFromRoute,
          pendingRematch: false,
        );
      }
    }
    if (local.distanceFromRoute <= 20) {
      _challenger = null;
      if (NavigationTrace.sink != null) {
        final geographic = route.match(point, hintSegment: previous.segment);
        if ((route.progressAt(geographic) - route.progressAt(previous)).abs() >
                reach &&
            geographic.distanceFromRoute <=
                local.distanceFromRoute + accuracy) {
          _report(
            route,
            previous,
            local,
            geographic,
            reach,
            'local_continuity',
          );
        }
      }
      return (
        match: local,
        routeOffset: local.distanceFromRoute,
        pendingRematch: false,
      );
    }

    final nearest = route.nearestMatch(point);
    final advantage = local.distanceFromRoute - nearest.distanceFromRoute;
    if (_anchor == null && fix == null && nearest.distanceFromRoute <= 40) {
      return (
        match: nearest,
        routeOffset: nearest.distanceFromRoute,
        pendingRematch: false,
      );
    }
    final strongAlternative =
        time != null &&
        accuracy <= 25 &&
        nearest.distanceFromRoute <= 12 &&
        advantage > math.max(10, uncertainty);
    if (strongAlternative) {
      final old = _challenger;
      final agrees =
          old != null &&
          time.isAfter(old.last) &&
          time.difference(old.last) <= const Duration(seconds: 3) &&
          (route.progressAt(old.match) - route.progressAt(nearest)).abs() <=
              reach;
      final first = agrees ? old.first : time;
      _challenger = (match: nearest, first: first, last: time);
      if (time.difference(first) >= const Duration(milliseconds: 1500)) {
        _challenger = null;
        _report(
          route,
          previous,
          local,
          nearest,
          reach,
          'distant_match_confirmed',
        );
        return (
          match: nearest,
          routeOffset: nearest.distanceFromRoute,
          pendingRematch: false,
        );
      }
    } else {
      _challenger = null;
    }
    if (nearest.segment != local.segment) {
      _report(
        route,
        previous,
        local,
        nearest,
        reach,
        strongAlternative ? 'distant_match_pending' : 'distant_match_weak',
      );
    }
    return (
      match: local,
      routeOffset: math.min(local.distanceFromRoute, nearest.distanceFromRoute),
      pendingRematch: strongAlternative,
    );
  }

  void _report(
    PreparedRoute route,
    RouteMatch previous,
    RouteMatch local,
    RouteMatch alternative,
    double reach,
    String reason,
  ) {
    final trace = NavigationTrace.sink;
    if (trace == null) return;
    final key = (local.segment, alternative.segment, reason);
    if (key == _lastDecision) return;
    _lastDecision = key;
    final remote = reason == 'distant_match_confirmed';
    trace('route_match', {
      'reason': reason,
      'previousSegment': previous.segment,
      'previousMeters': route.progressAt(previous),
      'selectedSegment': (remote ? alternative : local).segment,
      'reachableMeters': reach,
      'candidates': [
        for (final (candidate, selected) in [
          (local, !remote),
          (alternative, remote),
        ])
          {
            'segment': candidate.segment,
            'meters': route.progressAt(candidate),
            'offsetMeters': candidate.distanceFromRoute,
            'bearing': route.bearingAt(candidate),
            'selected': selected,
          },
      ],
    }, false);
  }

  void confirm(RouteMatch match, Point fix, DateTime? time, double accuracy) {
    _anchor = match;
    _anchorFix = fix;
    _anchorTime = time;
    _anchorAccuracy = accuracy;
  }
}
