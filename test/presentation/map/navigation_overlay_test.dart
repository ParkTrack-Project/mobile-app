import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile/core/localization/app_localizations.dart';
import 'package:mobile/presentation/providers/navigation_provider.dart';
import 'package:mobile/presentation/screens/map/widgets/navigation_overlay.dart';
import 'package:yandex_mapkit/yandex_mapkit.dart';

void main() {
  testWidgets('bottom bar shows distance, duration and ETA', (tester) async {
    await _pumpBottomBar(
      tester,
      const NavigationData(
        zoneId: 1,
        route: [],
        remainingMeters: 1600,
        remainingSeconds: 900,
        speedKmh: 40,
        currentPosition: Point(latitude: 0, longitude: 0),
        heading: 0,
      ),
    );

    expect(find.text('15 мин'), findsOneWidget);
    expect(find.text('1,6 км'), findsOneWidget);
    expect(find.bySemanticsLabel(AppStrings.ru.arrival), findsOneWidget);
    expect(find.byIcon(Icons.speed_rounded), findsNothing);
  });

  testWidgets('speed badge above the map highlights speed above 90 km/h', (
    tester,
  ) async {
    await _pumpBottomBar(
      tester,
      const NavigationData(
        zoneId: 1,
        route: [],
        remainingMeters: 1600,
        remainingSeconds: 900,
        speedKmh: 91,
        currentPosition: Point(latitude: 0, longitude: 0),
        heading: 0,
      ),
    );

    final speedText = tester.widget<Text>(find.text('91'));
    expect(speedText.style?.color, Colors.red.shade600);
    expect(find.bySemanticsLabel('91 км/ч'), findsOneWidget);
  });

  testWidgets('long navigation stats fit without ellipsis on narrow screens', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await _pumpBottomBar(
      tester,
      const NavigationData(
        zoneId: 1,
        route: [],
        remainingMeters: 9999,
        remainingSeconds: 35400,
        speedKmh: 999,
        currentPosition: Point(latitude: 0, longitude: 0),
        heading: 0,
      ),
    );

    expect(tester.takeException(), isNull);
    for (final text in ['9 ч 50 мин', '10 км']) {
      final widget = tester.widget<Text>(find.text(text));
      expect(widget.overflow, isNot(TextOverflow.ellipsis));
      final fitted = tester.widget<FittedBox>(
        find.ancestor(of: find.text(text), matching: find.byType(FittedBox)),
      );
      expect(fitted.fit, BoxFit.scaleDown);
    }
  });
}

Future<void> _pumpBottomBar(WidgetTester tester, NavigationData data) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        l10nProvider.overrideWithValue(AppStrings.ru),
        navigationProvider.overrideWith(() => _TestNavigationNotifier(data)),
      ],
      child: MaterialApp(
        home: Scaffold(
          body: Column(
            children: [
              const NavigationSpeed(),
              NavigationBottomBar(onFinish: () {}),
            ],
          ),
        ),
      ),
    ),
  );
}

class _TestNavigationNotifier extends NavigationNotifier {
  _TestNavigationNotifier(this.data);

  final NavigationData data;

  @override
  NavigationData? build() => data;
}
