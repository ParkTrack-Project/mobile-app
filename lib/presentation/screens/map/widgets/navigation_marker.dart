import 'dart:typed_data';
import 'dart:ui';

const navigationMarkerImageWidth = 96.0;
const navigationMarkerImageHeight = 114.0;
const _markerHeight = 70.0;
const _coordinateScale = _markerHeight / 96;

const _highlight = Color(0xffFFE16A);
const _gold = Color(0xffF5C332);
const _shade = Color(0xffD99B16);
const _bevel = Color(0xffB77A08);

/// Rasterizes the same vector drawing used for the native and Web markers.
/// The transparent image is centered on the user's position at any heading.
Future<Uint8List> buildNavigationMarkerBitmap({
  required double pixelRatio,
}) async {
  final recorder = PictureRecorder();
  final canvas = Canvas(recorder)
    ..scale(pixelRatio)
    ..translate(
      navigationMarkerImageWidth / 2 - 50 * _coordinateScale,
      (navigationMarkerImageHeight - _markerHeight) / 2,
    )
    ..scale(_coordinateScale);
  final silhouette = Path()
    ..moveTo(48.9, 2.2)
    ..quadraticBezierTo(50, -1.2, 51.1, 2.2)
    ..lineTo(91.4, 93.3)
    ..quadraticBezierTo(93.3, 97.4, 89.2, 95)
    ..lineTo(51.5, 76.8)
    ..quadraticBezierTo(50, 76, 48.5, 76.8)
    ..lineTo(10.8, 95)
    ..quadraticBezierTo(6.7, 97.4, 8.6, 93.3)
    ..close();
  canvas.drawPath(
    silhouette.shift(const Offset(0, 3 / _coordinateScale)),
    Paint()
      ..color = const Color(0x40000000)
      ..maskFilter = const MaskFilter.blur(
        BlurStyle.normal,
        6 / _coordinateScale,
      ),
  );
  canvas.drawPath(
    silhouette,
    Paint()
      ..shader = Gradient.linear(
        const Offset(26, 20),
        const Offset(70, 91),
        [_gold, _shade, _bevel],
        const [0, 0.6, 1],
      ),
  );

  final faces = Path()
    ..moveTo(50, 2)
    ..lineTo(88, 90)
    ..quadraticBezierTo(89, 92, 87, 91)
    ..lineTo(50, 73)
    ..lineTo(13, 91)
    ..quadraticBezierTo(11, 92, 12, 90)
    ..close();
  canvas.drawPath(
    faces,
    Paint()
      ..shader = Gradient.linear(
        const Offset(48, 25),
        const Offset(87, 91),
        [_gold, _shade, _bevel],
        const [0, 0.75, 1],
      ),
  );
  final litFace = Path()
    ..moveTo(50, 2)
    ..lineTo(50, 73)
    ..lineTo(13, 91)
    ..quadraticBezierTo(11, 92, 12, 90)
    ..close();
  canvas.drawPath(
    litFace,
    Paint()
      ..shader = Gradient.linear(
        const Offset(59, 31),
        const Offset(12, 85),
        [_highlight, _highlight, _gold, _shade],
        const [0, 0.32, 0.78, 1],
      ),
  );

  final picture = recorder.endRecording();
  try {
    final image = await picture.toImage(
      (navigationMarkerImageWidth * pixelRatio).round(),
      (navigationMarkerImageHeight * pixelRatio).round(),
    );
    try {
      final data = (await image.toByteData(format: ImageByteFormat.png))!;
      return data.buffer.asUint8List();
    } finally {
      image.dispose();
    }
  } finally {
    picture.dispose();
  }
}
