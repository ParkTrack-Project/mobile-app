import 'package:flutter_test/flutter_test.dart';
import 'package:mobile/core/services/android_heading_source.dart';

void main() {
  test('normalizes an initial heading', () {
    expect(smoothCircularHeading(-10, null), 350);
    expect(smoothCircularHeading(370, null), 10);
  });

  test('smooths across north using the shortest circular path', () {
    expect(smoothCircularHeading(10, 350, alpha: 0.5), closeTo(0, 0.0001));
    expect(smoothCircularHeading(350, 10, alpha: 0.5), closeTo(0, 0.0001));
  });

  test('ignores small fluctuations even when they cross north', () {
    final filter = CompassHeadingFilter();
    expect(filter.addSample(359.5), isTrue);
    expect(filter.advance(), 359.5);
    expect(filter.addSample(0.5), isFalse);
    expect(filter.addSample(359), isFalse);
    expect(filter.advance(), isNull);
  });

  test('keeps slow turns and approaches the latest heading in steps', () {
    final filter = CompassHeadingFilter();
    filter.addSample(350);
    expect(filter.advance(), 350);
    expect(filter.addSample(351), isFalse);
    expect(filter.addSample(352), isTrue);
    expect(filter.addSample(10), isTrue);
    expect(filter.advance(), closeTo(359, 0.001));
    expect(filter.advance(), closeTo(3.95, 0.001));
    for (var i = 0; i < 10; i++) {
      filter.advance();
    }
    expect(filter.advance(), isNull);
  });
}
