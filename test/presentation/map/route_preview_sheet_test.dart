import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile/core/localization/app_localizations.dart';
import 'package:mobile/domain/models/route_result.dart';
import 'package:mobile/presentation/screens/map/widgets/route_preview_sheet.dart';

void main() {
  test('derives arrival from the same duration shown in the route facts', () {
    expect(
      resolveRouteArrivalText(
        routeDurationSeconds: 360,
        fallbackText: '18:17',
        now: DateTime(2026, 9, 20, 11, 55),
      ),
      '12:01',
    );
    expect(
      resolveRouteArrivalText(
        routeDurationSeconds: 180,
        fallbackText: null,
        now: DateTime(2026, 9, 20, 23, 58),
      ),
      '00:01',
    );
    expect(
      resolveRouteArrivalText(
        routeDurationSeconds: null,
        fallbackText: '18:17',
      ),
      '18:17',
    );
  });

  testWidgets('shows route preview actions without a modal map blocker', (
    tester,
  ) async {
    var goPressed = false;
    var closePressed = false;
    const route = ActiveRoute(
      routeId: 1,
      status: 'ready',
      selectedZoneId: 2,
      routeDistanceMeters: 1400,
      routeDurationSeconds: 360,
      candidates: [],
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [l10nProvider.overrideWithValue(AppStrings.en)],
        child: MaterialApp(
          home: Scaffold(
            body: Align(
              alignment: Alignment.bottomCenter,
              child: SizedBox(
                height: 330,
                child: RoutePreviewSheet(
                  route: route,
                  zoneLat: 61,
                  zoneLon: 34,
                  onNavigateInApp: () => goPressed = true,
                  onClose: () => closePressed = true,
                ),
              ),
            ),
          ),
        ),
      ),
    );

    expect(find.text('Route Ready'), findsOneWidget);
    expect(find.text('Start navigation'), findsOneWidget);
    expect(find.text('Yandex Maps'), findsOneWidget);
    expect(find.bySemanticsLabel(RegExp(r'^Arrival')), findsOneWidget);
    expect(find.text('1.4 km'), findsOneWidget);
    expect(find.text('6 min'), findsOneWidget);
    expect(find.byIcon(Icons.navigation_rounded), findsOneWidget);
    expect(find.byIcon(Icons.share_outlined), findsNothing);
    expect(
      find.descendant(
        of: find.byType(RoutePreviewSheet),
        matching: find.byType(ModalBarrier),
      ),
      findsNothing,
    );

    await tester.tap(find.text('Start navigation'));
    expect(goPressed, isTrue);
    expect(find.text('Reset'), findsNothing);
    await tester.tap(find.byTooltip('Close'));
    expect(closePressed, isTrue);
  });
}
