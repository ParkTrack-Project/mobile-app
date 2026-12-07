import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/services.dart';

const navigationMarkerAsset = 'assets/navigation_marker.glb';
const unlitNavigationMarkerAsset = 'assets/navigation_marker_unlit.glb';

/// Read the shared zoom curve from the model metadata for native MapKit.
Future<List<List<double>>> loadNavigationMarkerScale() async {
  final bytes = await rootBundle.load(navigationMarkerAsset);
  final jsonStart = 20;
  final jsonSize = bytes.getUint32(12, Endian.little);
  final gltf =
      jsonDecode(
            utf8.decode(
              Uint8List.sublistView(bytes, jsonStart, jsonStart + jsonSize),
            ),
          )
          as Map<String, dynamic>;
  return [
    for (final point in gltf['extras']['zoomLengths'] as List<dynamic>)
      [for (final value in point as List<dynamic>) (value as num).toDouble()],
  ];
}
