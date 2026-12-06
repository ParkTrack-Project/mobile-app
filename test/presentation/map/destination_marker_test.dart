import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:mobile/presentation/screens/map/widgets/destination_marker.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('the high-resolution destination pin is anchored at its tip', () async {
    final bytes = await buildDestinationPinBitmap();
    final codec = await ui.instantiateImageCodec(bytes);
    final frame = await codec.getNextFrame();

    expect(destinationMarkerAnchor.dx, 0.5);
    expect(destinationMarkerAnchor.dy, 35 / 40);
    expect(frame.image.width, destinationMarkerSize.width);
    expect(frame.image.height, destinationMarkerSize.height);
    final pixels = await frame.image.toByteData(
      format: ui.ImageByteFormat.rawRgba,
    );
    int alpha(int x, int y) =>
        pixels!.getUint8(((y * frame.image.width + x) * 4) + 3);
    expect(alpha(64, 53), 255);
    expect(alpha(64, 138), greaterThan(200));
    expect(alpha(64, 141), lessThan(150));
    expect(alpha(1, 1), 0);
    expect(frame.image.width * destinationMarkerScale, 32);
    frame.image.dispose();
    codec.dispose();
  });
}
