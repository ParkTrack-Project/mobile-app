import 'dart:math' as math;

import '../../core/utils/nav_math.dart';
import '../../domain/models/zone.dart';
import 'navigation_provider.dart';
import 'routing_provider.dart';

/// Optional status messages never take priority over driving directions.
class VoiceEvents {
  bool _lost = false;
  bool _rerouting = false;
  bool _traffic = false;
  bool _parking = false;
  bool? _full;
  int? _zone;
  Object? _route;
  DateTime? _last;

  void mark(DateTime now) => _last = now;

  bool _safe(NavigationData nav, DateTime now) {
    final turn = nav.nextTurn;
    return !nav.hasArrived &&
        nav.isSnapped &&
        !nav.locationUncertain &&
        !nav.isOffRoute &&
        !nav.isRecalculating &&
        nav.distanceToRouteStart == null &&
        (_last == null ||
            now.difference(_last!) >= const Duration(seconds: 6)) &&
        (turn == null ||
            turn.distanceMeters > math.max(80, nav.speedKmh / 3.6 * 10));
  }

  static RouteTraffic ahead(NavigationData nav) {
    var distance = 0.0;
    for (final line in nav.lines) {
      if (line.traffic.index >= RouteTraffic.heavy.index) return line.traffic;
      for (var i = 1; i < line.points.length; i++) {
        distance += navDistanceM(line.points[i - 1], line.points[i]);
        if (distance > 400) return RouteTraffic.unknown;
      }
    }
    return RouteTraffic.unknown;
  }

  String? alternatives(
    NavigationData nav,
    DateTime now, {
    required bool faster,
  }) {
    if (!_safe(nav, now)) return null;
    if (faster) return 'faster';
    if (ahead(nav).index >= RouteTraffic.jam.index) {
      _traffic = true;
      return 'trafficAlternative';
    }
    return null;
  }

  String? update(
    NavigationData nav,
    DateTime now,
    List<Zone> Function() zones, {
    String? maneuver,
  }) {
    if (_zone != nav.zoneId) {
      _zone = nav.zoneId;
      _parking = false;
      _full = null;
      _nearby = false;
    }
    if (!identical(_route, nav.route)) {
      _route = nav.route;
      _traffic = false;
    }
    final recovered = _lost && !nav.locationUncertain;
    final lost = !_lost && nav.locationUncertain;
    _lost = nav.locationUncertain;
    final reroute = !_rerouting && nav.isRecalculating;
    if (nav.isRecalculating) _rerouting = true;
    if (nav.isSnapped && !nav.isOffRoute && !nav.isRecalculating) {
      _rerouting = false;
    }
    if (maneuver != null) return maneuver;
    if (lost) return 'lost';
    if (_lost) return null;
    if (reroute) return 'rerouting';
    if (recovered &&
        nav.isSnapped &&
        !nav.isRecalculating &&
        !nav.isOffRoute &&
        !nav.hasArrived) {
      return 'recovered';
    }
    if (!_safe(nav, now)) return null;
    if (nav.zoneId != destinationRouteZoneId && nav.remainingMeters <= 400) {
      final current = zones();
      final zone = current.where((z) => z.zoneId == nav.zoneId).firstOrNull;
      if (nav.remainingMeters <= 110 && !_parking) {
        _parking = true;
        return _side(nav, zone);
      }
      if (zone != null && _fresh(zone, now) && nav.remainingMeters > 110) {
        final full = zone.freeCount == 0;
        if (_full != full) {
          _full = full;
          return full ? 'full' : 'available';
        }
        if (full &&
            current.any(
              (other) =>
                  other.zoneId != zone.zoneId &&
                  _fresh(other, now) &&
                  other.freeCount > 0 &&
                  other.isPrivate != true &&
                  other.isAccessible != false &&
                  other.geometry.isNotEmpty &&
                  nav.route.isNotEmpty &&
                  navDistanceM(nav.route.last, other.geometry.first) <= 200,
            )) {
          if (!_nearby) {
            _nearby = true;
            return 'nearby';
          }
        }
      }
    }
    if (!_traffic &&
        nav.remainingMeters > 400 &&
        ahead(nav).index >= RouteTraffic.heavy.index) {
      _traffic = true;
      return 'traffic';
    }
    return null;
  }

  bool _nearby = false;

  bool _fresh(Zone zone, DateTime now) {
    final stamp = zone.occupancyUpdatedAt;
    return zone.isActive &&
        zone.hasForecast &&
        zone.forecastFor == null &&
        zone.capacity > 0 &&
        zone.freeCount >= 0 &&
        zone.freeCount <= zone.capacity &&
        stamp != null &&
        !stamp.isAfter(now) &&
        now.difference(stamp) <= const Duration(minutes: 1);
  }

  String _side(NavigationData nav, Zone? zone) {
    if (zone == null || zone.geometry.isEmpty || nav.route.length < 2) {
      return 'parking';
    }
    final end = nav.route.last;
    final before = nav.route.reversed
        .where((p) => navDistanceM(p, end) >= 15)
        .firstOrNull;
    if (before == null) return 'parking';
    final course = navBearingDeg(before, end);
    final offsets = zone.geometry.map((point) {
      final distance = navDistanceM(end, point);
      if (distance > 80) return 0.0;
      return distance *
          math.sin((navBearingDeg(end, point) - course) * math.pi / 180);
    }).toList();
    if (offsets.every((d) => d > 4)) return 'parkingRight';
    if (offsets.every((d) => d < -4)) return 'parkingLeft';
    return 'parking';
  }
}
