import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yandex_mapkit/yandex_mapkit.dart';

void main() {
  testWidgets(
    'sends a basemap theme immediately and only once',
    (tester) async {
      final messenger = tester.binding.defaultBinaryMessenger;
      final updates = <Map<Object?, Object?>>[];
      messenger.setMockMethodCallHandler(SystemChannels.platform_views, (
        call,
      ) async {
        if (call.method == 'create') {
          final id = (call.arguments as Map<Object?, Object?>)['id'];
          final channel = MethodChannel('yandex_mapkit/yandex_map_$id');
          messenger.setMockMethodCallHandler(channel, (call) async {
            if (call.method == 'updateMapOptions') {
              updates.add(call.arguments as Map<Object?, Object?>);
            }
            return null;
          });
          addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
        }
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(
          SystemChannels.platform_views,
          null,
        ),
      );

      late YandexMapController controller;
      Future<void> showMap(bool dark, {bool zoomGestures = true}) =>
          tester.pumpWidget(
            Directionality(
              textDirection: TextDirection.ltr,
              child: YandexMap(
                nightModeEnabled: dark,
                zoomGesturesEnabled: zoomGestures,
                onMapCreated: (value) => controller = value,
              ),
            ),
          );

      await showMap(false);
      await tester.pumpAndSettle();
      await controller.setNightModeEnabled(true);
      expect(updates, [
        {'nightModeEnabled': true},
      ]);

      await showMap(true, zoomGestures: false);
      expect(updates, [
        {'nightModeEnabled': true},
        {'zoomGesturesEnabled': false},
      ]);

      await showMap(false, zoomGestures: false);
      expect(updates.last, {'nightModeEnabled': false});
    },
    variant: TargetPlatformVariant({TargetPlatform.iOS}),
  );
}
