import 'dart:math' as math;
import 'dart:ui';

import 'package:yandex_mapkit/yandex_mapkit.dart';

import 'nav_math.dart';

double navigationBearingDelta(double from, double to) =>
    (to - from + 540) % 360 - 180;

Point _blend(Point from, Point to, double t) => Point(
  latitude: from.latitude + (to.latitude - from.latitude) * t,
  longitude:
      (from.longitude +
              navigationBearingDelta(from.longitude, to.longitude) * t +
              540) %
          360 -
      180,
);

/// Places the camera ahead of the marker during cruise so the marker sits
/// near the lower part of the usable map viewport without changing its
/// geographic position.
Point navigationCruiseCameraCenter({
  required Point marker,
  required double bearing,
  required double zoom,
  required Size viewport,
}) {
  final aheadPixels = viewport.height * .25;
  final meters =
      aheadPixels *
      NavigationMapStyle.metersPerLogicalPixel(marker.latitude, zoom);
  final angle = bearing * math.pi / 180;
  final angular = meters / 6371000;
  final latitude = marker.latitude * math.pi / 180;
  final shiftedLatitude = math.asin(
    math.sin(latitude) * math.cos(angular) +
        math.cos(latitude) * math.sin(angular) * math.cos(angle),
  );
  final shiftedLongitude =
      marker.longitude * math.pi / 180 +
      math.atan2(
        math.sin(angle) * math.sin(angular) * math.cos(latitude),
        math.cos(angular) - math.sin(latitude) * math.sin(shiftedLatitude),
      );
  return Point(
    latitude: shiftedLatitude * 180 / math.pi,
    longitude: ((shiftedLongitude * 180 / math.pi + 540) % 360) - 180,
  );
}

/// The request sent to the map keeps the target, bearing, scale and tilt on
/// the same clock, including when a new fix arrives during a transition.
class NavigationCameraPose {
  const NavigationCameraPose({
    required this.center,
    required this.bearing,
    required this.zoom,
    required this.tilt,
  });

  final Point center;
  final double bearing;
  final double zoom;
  final double tilt;

  NavigationCameraPose advance(NavigationCameraPose target, double seconds) {
    final bearingDelta = navigationBearingDelta(bearing, target.bearing);
    final centerBlend = 1 - math.exp(-seconds / .15);
    final angleBlend = 1 - math.exp(-seconds / .16);
    final lensBlend = 1 - math.exp(-seconds / .32);
    double step(double current, double delta, double blend, double limit) =>
        current + (delta * blend).clamp(-limit * seconds, limit * seconds);
    return NavigationCameraPose(
      center: navDistanceM(center, target.center) < .20
          ? target.center
          : _blend(center, target.center, centerBlend),
      bearing: (step(bearing, bearingDelta, angleBlend, 185) + 360) % 360,
      zoom: step(zoom, target.zoom - zoom, lensBlend, 1.65),
      tilt: step(tilt, target.tilt - tilt, lensBlend, 34),
    );
  }

  bool near(NavigationCameraPose target) =>
      navDistanceM(center, target.center) < .2 &&
      navigationBearingDelta(bearing, target.bearing).abs() < .25 &&
      (zoom - target.zoom).abs() < .015 &&
      (tilt - target.tilt).abs() < .2;
}

({Point center, double zoom}) frameNavigationManeuver({
  required Point marker,
  required PreparedRoute? route,
  required RouteMatch? match,
  required NavTurn? turn,
  required Size viewport,
  required double bearing,
  required double zoom,
  required double tilt,
}) {
  if (route == null ||
      match == null ||
      turn == null ||
      turn.direction == TurnDirection.arrive ||
      turn.distanceMeters > 135 ||
      viewport.width < 100 ||
      viewport.height < 95) {
    return (center: marker, zoom: zoom);
  }
  final turnMeters = route.progressAt(match) + turn.distanceMeters;
  final junction = route.matchAtProgress(
    turnMeters,
    hintSegment: match.segment,
  );
  final exit = route.matchAtProgress(
    turnMeters + 13,
    hintSegment: junction.segment,
  );
  final entry = route.matchAtProgress(
    turnMeters - 10,
    hintSegment: junction.segment,
  );
  final lead =
      (turn.distanceMeters / 20).clamp(0.0, 1.0) *
      ((135 - turn.distanceMeters) / 35).clamp(0.0, 1.0);
  final middle = _blend(
    marker,
    _blend(junction.projectedPoint, exit.projectedPoint, .25),
    .46 * lead,
  );
  final orientation = bearing * math.pi / 180;
  var requiredScale = 0.0;
  for (final point in [
    marker,
    entry.projectedPoint,
    junction.projectedPoint,
    exit.projectedPoint,
  ]) {
    final north = (point.latitude - middle.latitude) * 111195;
    final east =
        navigationBearingDelta(middle.longitude, point.longitude) *
        111195 *
        math.cos(middle.latitude * math.pi / 180);
    final horizontal =
        (east * math.cos(orientation) - north * math.sin(orientation)).abs();
    final vertical =
        (east * math.sin(orientation) + north * math.cos(orientation)).abs();
    final width = viewport.width * .42;
    final height = viewport.height * (.40 - tilt.clamp(0.0, 60.0) / 600);
    requiredScale = math.max(
      requiredScale,
      math.max(horizontal / width, vertical / height),
    );
  }
  final scale = NavigationMapStyle.metersPerLogicalPixel(marker.latitude, zoom);
  return (
    center: middle,
    zoom: requiredScale <= scale
        ? zoom
        : zoom - math.log(requiredScale / scale) / math.ln2,
  );
}
