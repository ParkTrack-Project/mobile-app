import 'package:flutter_test/flutter_test.dart';
import 'package:mobile/core/utils/headlight_reach.dart';

void main() {
  test('anchors and interpolates the beam length curve', () {
    for (final (speed, reach) in HeadlightReach.targets) {
      expect(HeadlightReach.lengthAt(speed), reach);
    }
    expect(HeadlightReach.lengthAt(50), closeTo(1.05, 0.00001));
    expect(HeadlightReach.lengthAt(140), 1.25);
    expect(HeadlightReach.lengthAt(double.nan), 1);
  });

  test('filters changing speed and resets on unreliable data', () {
    final controller = HeadlightReach();
    final start = DateTime.utc(2026, 12, 1);
    controller.update(start, 0, 1, 7);
    expect(controller.multiplier, .85);
    controller.update(start.add(const Duration(milliseconds: 300)), 25, 1, 8);
    expect(controller.multiplier, greaterThan(.85));
    expect(controller.multiplier, lessThan(1.25));
    controller.update(start.add(const Duration(milliseconds: 600)), 25, 8, 8);
    expect(controller.multiplier, 1);
  });
}
