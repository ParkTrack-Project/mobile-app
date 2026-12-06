import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yandex_mapkit/yandex_mapkit.dart';

void main() {
  const solid = PolylineMapObject(
    mapId: MapObjectId('navigation-route'),
    polyline: Polyline(
      points: [
        Point(latitude: 59.9, longitude: 30.3),
        Point(latitude: 59.9, longitude: 30.4),
        Point(latitude: 59.9, longitude: 30.5),
        Point(latitude: 59.9, longitude: 30.6),
      ],
    ),
    strokeColor: Colors.blue,
    zIndex: 9,
  );

  test(
    'native polyline sends a palette and the ordered index of each edge',
    () {
      final colored = solid.copyWith(
        strokeColors: const [Colors.green, Colors.red, Colors.green],
        gradientLength: 12,
      );

      final json = colored.toJson();
      expect(json['strokePalette'], [0xff4caf50, 0xfff44336]);
      expect(json['strokeColorIndices'], [0, 1, 0]);
      expect(json['gradientLength'], 12);
      expect(json['zIndex'], 9);
      expect(colored.clone(), colored);
      expect(
        colored.dup(const MapObjectId('navigation-outline')).toJson(),
        containsPair('strokeColorIndices', [0, 1, 0]),
      );
      expect(colored, isNot(solid.copyWith(gradientLength: 12)));
    },
  );

  test('native polyline can switch back to a solid stroke', () {
    final colored = solid.copyWith(
      strokeColors: const [Colors.green, Colors.red, Colors.green],
    );
    final cleared = colored.copyWith(strokeColors: const []);

    expect(cleared, solid);
    expect(cleared.toJson()['strokeColor'], 0xff2196f3);
    expect(cleared.toJson(), isNot(contains('strokePalette')));
    expect(cleared.toJson(), isNot(contains('strokeColorIndices')));
  });

  test('native polyline rejects colors without a matching geometry edge', () {
    final colored = solid.copyWith(strokeColors: const [Colors.green]);

    expect(colored.toJson, throwsArgumentError);
  });
}
