import 'package:flutter_test/flutter_test.dart';
import 'package:mobile/core/utils/navigation_visual_motion.dart';
import 'package:yandex_mapkit/yandex_mapkit.dart';

void main() {
  test(
    'adapts visual correction to the real interval between position fixes',
    () {
      final regular = _motion(gapMs: 480, distance: 5, speed: 40);
      final slow = _motion(gapMs: 1250, distance: 10, speed: 40);
      expect(regular.correction, greaterThan(Duration.zero));
      expect(slow.correction, greaterThan(regular.correction));
      expect(
        slow.correction,
        lessThanOrEqualTo(const Duration(milliseconds: 600)),
      );
    },
  );

  test('a large jump or stale interval never starts a visual forecast', () {
    for (final motion in [
      _motion(gapMs: 500, distance: 90, speed: 30),
      _motion(gapMs: -30, distance: 5, speed: 30),
      _motion(gapMs: 600, distance: 10, speed: 30, sameRoute: false),
    ]) {
      expect(motion.correction, Duration.zero);
      expect(motion.allowForecast, false);
    }
    final recovered = _motion(gapMs: 8000, distance: 5, speed: 30);
    expect(recovered.correction, greaterThan(Duration.zero));
    expect(recovered.allowForecast, false);
  });

  test(
    'a stationary trace suppresses small jitter without hiding a real move',
    () {
      final stopped = _motion(gapMs: 500, distance: 1.5, speed: .4);
      expect(stopped.jitterMeters, greaterThan(1.5));
      expect(stopped.allowForecast, false);
      final moving = _motion(gapMs: 500, distance: 7, speed: 25);
      expect(moving.jitterMeters, 0);
      expect(moving.allowForecast, true);
    },
  );

  test('samples the actual path across bends and the anti-meridian', () {
    const a = Point(latitude: 0, longitude: 179.999);
    const b = Point(latitude: 0, longitude: -179.999);
    const c = Point(latitude: .002, longitude: -179.999);
    final path = NavigationMotionPath([a, b, c]);
    final before = path.pointAt(.25);
    expect(before.longitude.abs(), closeTo(180, 0.00001));
    expect(before.latitude, 0);
    final after = path.pointAt(.75);
    expect(after.longitude, closeTo(b.longitude, 0.00001));
    expect(after.latitude, closeTo(.001, 0.00001));
    expect(path.tailAt(.75), [after, c]);
    expect(path.pointAt(1), c);
  });
}

NavigationMotionPolicy _motion({
  required int gapMs,
  required double distance,
  required double speed,
  bool sameRoute = true,
}) => NavigationMotionPolicy.forFix(
  fixTime: 50_000_000 + gapMs * 1000,
  previousFixTime: 50_000_000,
  distanceMeters: distance,
  speedKmh: speed,
  sameRoute: sameRoute,
  matchedPath: true,
);
