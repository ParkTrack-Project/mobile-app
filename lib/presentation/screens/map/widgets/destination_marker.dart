import 'package:flutter/services.dart';

const destinationMarkerAnchor = Offset(0.5, 35 / 40);
const destinationMarkerSize = Size(128, 160);
const destinationMarkerScale = 0.25;

Future<Uint8List> buildDestinationPinBitmap() async {
  final data = await rootBundle.load('assets/destination_marker.png');
  return Uint8List.sublistView(data);
}
