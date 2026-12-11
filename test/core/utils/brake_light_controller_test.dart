import 'package:flutter_test/flutter_test.dart';
import 'package:mobile/core/utils/brake_light_controller.dart';

void main() {
  test(
    'bicycle deceleration lights the marker and an unknown estimate clears it',
    () {
      final controller = BrakeLightController();
      final start = DateTime.utc(2025);
      expect(controller.observe(time: start, speed: 4, acceleration: -.9), 0);
      final braking = start.add(const Duration(milliseconds: 400));
      expect(
        controller.observe(time: braking, speed: 3.6, acceleration: -1),
        greaterThan(.3),
      );
      final switched = braking.add(const Duration(milliseconds: 400));
      expect(
        controller.observe(time: switched, speed: 3.6, acceleration: null),
        0,
      );
    },
  );
  final time = DateTime.utc(2026, 12, 1);
  late BrakeLightController brake;
  setUp(() => brake = BrakeLightController());

  double feed(
    int ms,
    double speed, {
    double accuracy = 1,
    double distance = 1,
  }) => brake.update(
    time: time.add(Duration(milliseconds: ms)),
    speed: speed,
    speedError: accuracy,
    positionError: 5,
    displacement: distance,
  );

  test('confirms deceleration and holds while reliably stopped', () {
    expect(feed(0, 3.5), 0);
    expect(feed(100, 3), 0);
    expect(feed(400, 1.75), greaterThan(0));
    expect(feed(800, 0), greaterThan(0));
    expect(feed(1300, 0), greaterThan(0));
    expect(feed(1800, 2), 0);
  });

  test(
    'does not light for jitter, pauses, stale samples, missing speed or jumps',
    () {
      expect(feed(0, 10), 0);
      expect(feed(500, 9.9), 0);
      expect(feed(400, 0), 0);
      expect(feed(1000, 0, distance: 300), 0);
      expect(feed(1500, 0, accuracy: 10), 0);
      expect(feed(4500, 0), 0);
      expect(feed(8500, 0), 0);
    },
  );
}
