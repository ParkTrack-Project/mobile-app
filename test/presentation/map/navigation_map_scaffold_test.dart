import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile/presentation/screens/map/widgets/navigation_map_scaffold.dart';

void main() {
  testWidgets(
    'light Android guidance paints black insets and restores the map style on exit',
    (tester) async {
      Future<void> show({required bool guiding, bool dark = false}) =>
          tester.pumpWidget(
            MaterialApp(
              theme: dark ? ThemeData.dark() : ThemeData.light(),
              home: NavigationMapScaffold(
                isNavigating: guiding,
                body: const SafeArea(child: SizedBox.expand()),
              ),
            ),
          );
      final scaffold = find.byType(Scaffold);
      SystemUiOverlayStyle style() => tester
          .widget<AnnotatedRegion<SystemUiOverlayStyle>>(
            find.byType(AnnotatedRegion<SystemUiOverlayStyle>),
          )
          .value;

      await show(guiding: false);
      expect(tester.widget<Scaffold>(scaffold).backgroundColor, isNull);
      expect(style().statusBarIconBrightness, Brightness.dark);

      await show(guiding: true);
      expect(tester.widget<Scaffold>(scaffold).backgroundColor, Colors.black);
      expect(style().statusBarColor, Colors.transparent);
      expect(style().systemNavigationBarColor, Colors.transparent);
      expect(style().statusBarIconBrightness, Brightness.light);
      expect(style().systemNavigationBarIconBrightness, Brightness.light);
      expect(style().systemNavigationBarContrastEnforced, isFalse);

      await show(guiding: false);
      expect(tester.widget<Scaffold>(scaffold).backgroundColor, isNull);
      expect(style().statusBarIconBrightness, Brightness.dark);
      expect(style().systemNavigationBarIconBrightness, Brightness.dark);

      await show(guiding: true, dark: true);
      await tester.pumpAndSettle();
      expect(tester.widget<Scaffold>(scaffold).backgroundColor, isNull);
      expect(style().statusBarIconBrightness, Brightness.light);
    },
    variant: const TargetPlatformVariant({TargetPlatform.android}),
  );
}
