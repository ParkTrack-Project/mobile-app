import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:mobile/presentation/screens/map/widgets/navigation_marker.dart';

void main() {
  test(
    'draws a screen-sized folded golden arrow with a diffuse shadow',
    () async {
      final png = await buildNavigationMarkerBitmap(pixelRatio: 2);
      final codec = await ui.instantiateImageCodec(png);
      final frame = await codec.getNextFrame();
      final image = frame.image;
      addTearDown(image.dispose);
      addTearDown(codec.dispose);
      expect(image.width, navigationMarkerImageWidth * 2);
      expect(image.height, navigationMarkerImageHeight * 2);

      final rgba = (await image.toByteData())!;
      List<int> color(int x, int y) {
        final index = (y * 2 * image.width + x * 2) * 4;
        return [for (var i = 0; i < 4; i++) rgba.getUint8(index + i)];
      }

      final left = color(42, 63);
      final right = color(54, 63);
      expect(left[3], 255);
      expect(right[3], 255);
      expect(left[0], greaterThanOrEqualTo(245));
      expect(left[1], greaterThan(right[1]));
      expect(right[0], greaterThanOrEqualTo(217));
      expect(right[1], greaterThan(right[2]));
      expect(color(48, 87)[3], lessThan(64)); // Concave rear edge.
      expect(color(24, 96)[3], inInclusiveRange(1, 63)); // Shadow under a wing.
      expect(color(0, 0)[3], 0);
    },
  );
}
