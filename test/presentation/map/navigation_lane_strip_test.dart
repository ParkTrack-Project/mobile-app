import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile/core/localization/app_localizations.dart';
import 'package:mobile/core/utils/navigation_lanes.dart';
import 'package:mobile/presentation/screens/map/widgets/navigation_lane_strip.dart';

void main() {
  for (final brightness in Brightness.values) {
    testWidgets(
      'lane glyphs fit, retain order and expose recommendation in $brightness',
      (tester) async {
        final lane = parseLaneSigns([
          [
            1,
            1,
            [
              [
                ['left'],
                false,
                false,
              ],
              [
                ['straight', 'right'],
                true,
                false,
              ],
              [
                ['right'],
                true,
                true,
              ],
            ],
          ],
        ]).single.lanes;
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData(brightness: brightness),
            home: Scaffold(
              body: Center(
                child: SizedBox(
                  width: 80,
                  child: NavigationLaneStrip(
                    lanes: lane,
                    strings: AppStrings.en,
                  ),
                ),
              ),
            ),
          ),
        );

        final left = find.bySemanticsLabel('Other lane');
        final center = find.bySemanticsLabel('Permitted lane');
        final right = find.bySemanticsLabel('Recommended lane');
        expect(
          tester.getCenter(left).dx,
          lessThan(tester.getCenter(center).dx),
        );
        expect(
          tester.getCenter(center).dx,
          lessThan(tester.getCenter(right).dx),
        );
        expect(tester.getSemantics(center).value, 'Straight ahead, Turn right');
        expect(tester.takeException(), isNull);
      },
    );
  }
}
