import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:mobile/core/utils/nav_math.dart';
import 'package:mobile/core/utils/navigation_camera_motion.dart';
import 'package:yandex_mapkit/yandex_mapkit.dart';

void main() {
  test(
    'retargeting a camera pose crosses north without a bearing or lens jump',
    () {
      const initial = NavigationCameraPose(
        center: Point(latitude: 61, longitude: 34),
        bearing: 358,
        zoom: 17,
        tilt: 24,
      );
      const turn = NavigationCameraPose(
        center: Point(latitude: 61.0002, longitude: 34),
        bearing: 3,
        zoom: 19,
        tilt: 12,
      );
      final first = initial.advance(turn, .032);
      expect(
        navigationBearingDelta(initial.bearing, first.bearing),
        inExclusiveRange(0, 5),
      );
      expect(first.zoom - initial.zoom, lessThan(.06));
      expect(initial.tilt - first.tilt, lessThan(1.2));
      expect(first.center.latitude, inExclusiveRange(61, 61.0002));
      var stopped = first;
      for (var index = 0; index < 130; index++) {
        stopped = stopped.advance(turn, .032);
      }
      expect(stopped.near(turn), isTrue);
      final restored = stopped.advance(initial, .032);
      expect(
        navigationBearingDelta(stopped.bearing, restored.bearing),
        greaterThan(-6),
      );
      expect(restored.zoom, greaterThan(18.9));
    },
  );

  test('a narrow unobstructed viewport frames the turn and outgoing road', () {
    final route = PreparedRoute(const [
      Point(latitude: 0, longitude: 0),
      Point(latitude: .0008, longitude: 0),
      Point(latitude: .0008, longitude: .001),
    ]);
    final match = route.matchAtProgress(25, hintSegment: 0);
    final frame = frameNavigationManeuver(
      marker: match.projectedPoint,
      route: route,
      match: match,
      turn: route.nextTurn(match),
      viewport: const Size(165, 155),
      bearing: 0,
      zoom: 20,
      tilt: 35,
    );
    expect(frame.center.latitude, greaterThan(match.projectedPoint.latitude));
    expect(frame.center.latitude, lessThan(route.points[1].latitude));
    expect(frame.zoom, lessThan(20));
  });

  test('cruise camera center is ahead of the marker for a lower screen anchor', () {
    const marker = Point(latitude: 61, longitude: 34);
    final center = navigationCruiseCameraCenter(
      marker: marker,
      bearing: 0,
      zoom: 17,
      viewport: const Size(360, 600),
    );
    expect(center.latitude, greaterThan(marker.latitude));
    expect(center.longitude, closeTo(marker.longitude, 1e-8));
  });
}
