import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile/presentation/screens/map/widgets/navigation_marker.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('ships a beveled 3D body, paired lights and ground effects', () async {
    final model = await rootBundle.load(navigationMarkerAsset);
    expect(model.getUint32(0, Endian.little), 0x46546c67);
    final jsonSize = model.getUint32(12, Endian.little);
    final gltf =
        jsonDecode(utf8.decode(Uint8List.sublistView(model, 20, 20 + jsonSize)))
            as Map<String, dynamic>;
    final meshes = gltf['meshes'] as List<dynamic>;
    final accessors = gltf['accessors'] as List<dynamic>;
    expect(meshes.map((mesh) => mesh['name']), [
      'Ground effects',
      'Emerald body',
      'Rear LEDs',
      'Rear LED glow',
    ]);
    final body = meshes[1]['primitives'][0];
    for (final mesh in meshes) {
      final attributes = mesh['primitives'][0]['attributes'] as Map;
      expect(
        attributes.keys,
        containsAll(['POSITION', 'NORMAL', 'TEXCOORD_0']),
      );
    }
    final bounds = accessors[body['attributes']['POSITION']];
    expect(bounds['max'][1], greaterThan(0.3));
    expect(bounds['min'][1], closeTo(0.055, 0.001));
    expect(bounds['max'][2] - bounds['min'][2], closeTo(1, 0.003));
    expect(
      meshes
              .expand<dynamic>((mesh) => mesh['primitives'])
              .fold<int>(
                0,
                (count, primitive) =>
                    count + accessors[primitive['indices']]['count'] as int,
              ) /
          3,
      lessThan(6500),
    );
    expect(await loadNavigationMarkerScale(), [
      [10, 22.4],
      [12, 26.6],
      [13, 30.8],
      [14, 35],
      [15, 39.2],
      [16, 43.4],
      [17, 47.6],
      [18, 51.8],
    ]);
    final ground = meshes[0]['primitives'][0];
    final groundBounds = accessors[ground['attributes']['POSITION']];
    final reach = (bounds['min'][2] as num) - (groundBounds['min'][2] as num);
    expect(reach, inInclusiveRange(.25, .30));
    expect(gltf['samplers'][0]['minFilter'], 9987);
  });
}
