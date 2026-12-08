import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile/core/localization/app_localizations.dart';
import 'package:mobile/core/utils/nav_math.dart';
import 'package:mobile/presentation/providers/navigation_provider.dart';
import 'package:mobile/presentation/screens/map/widgets/navigation_overlay.dart';
import 'package:yandex_mapkit/yandex_mapkit.dart';

void main() {
  testWidgets('turn card keeps the localized instruction in semantics', (
    tester,
  ) async {
    await _pumpOverlay(
      tester,
      _navigationData(nextTurn: const NavTurn(TurnDirection.right, 250)),
    );

    expect(find.text('250 м'), findsOneWidget);
    expect(find.text(AppStrings.ru.turnRight), findsNothing);
    final instruction = find.bySemanticsLabel(AppStrings.ru.turnRight);
    expect(tester.getSemantics(instruction).value, '250 м');
  });

  testWidgets('turn card shows the arrival and recalculation messages', (
    tester,
  ) async {
    await _pumpOverlay(
      tester,
      _navigationData(isOffRoute: true, isRecalculating: true),
    );

    expect(find.text(AppStrings.ru.recalculating), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    await _pumpOverlay(tester, _navigationData(isOffRoute: true));
    expect(find.text(AppStrings.ru.recalculating), findsNothing);
    expect(find.text(AppStrings.ru.offRoute), findsOneWidget);

    // Reset the scope before providing a different navigation state.
    await tester.pumpWidget(const SizedBox.shrink());
    await _pumpOverlay(tester, _navigationData(remainingMeters: 10));

    expect(find.text(AppStrings.ru.arrival), findsOneWidget);
  });

  testWidgets('turn card fits a long outgoing street on a narrow screen', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(280, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    const name = 'Straße der Internationalen Städtepartnerschaften';
    await _pumpOverlay(
      tester,
      _navigationData(
        nextTurn: const NavTurn(TurnDirection.right, 250, streetName: name),
      ),
      textScaler: const TextScaler.linear(2),
    );

    expect(tester.takeException(), isNull);
    expect(
      tester.widget<Text>(find.text(name)).overflow,
      TextOverflow.ellipsis,
    );
    expect(find.text('250 м'), findsOneWidget);
    expect(find.byIcon(Icons.turn_right_rounded), findsOneWidget);
    final icon = tester.getRect(find.byIcon(Icons.turn_right_rounded));
    final distance = tester.getRect(find.text('250 м'));
    final street = tester.getRect(find.text(name));
    expect(distance.left, greaterThan(icon.right));
    expect(street.left, greaterThan(icon.right));
    expect(street.top, greaterThanOrEqualTo(distance.bottom));
    expect(
      tester
          .widget<FittedBox>(
            find.ancestor(
              of: find.text('250 м'),
              matching: find.byType(FittedBox),
            ),
          )
          .fit,
      BoxFit.scaleDown,
    );
    expect(
      find.bySemanticsLabel('${AppStrings.ru.turnRight}, $name'),
      findsOneWidget,
    );
  });

  testWidgets('bottom bar shows distance, duration and ETA', (tester) async {
    await _pumpOverlay(tester, _navigationData());

    expect(find.text('15 мин'), findsOneWidget);
    expect(find.text('1,6 км'), findsOneWidget);
    expect(find.text('•'), findsOneWidget);
    expect(
      tester.getCenter(find.text('1,6 км')).dx,
      lessThan(tester.getCenter(find.text('•')).dx),
    );
    expect(find.bySemanticsLabel(AppStrings.ru.distanceLabel), findsOneWidget);
    expect(find.bySemanticsLabel(AppStrings.ru.arrival), findsOneWidget);
    expect(find.byIcon(Icons.speed_rounded), findsNothing);
  });

  testWidgets('bottom traffic strip uses a deeper palette in the light theme', (
    tester,
  ) async {
    final route = PreparedRoute(
      const [
        Point(latitude: 0, longitude: 0),
        Point(latitude: 0, longitude: .001),
        Point(latitude: 0, longitude: .002),
        Point(latitude: 0, longitude: .003),
        Point(latitude: 0, longitude: .004),
      ],
      traffic: const [
        RouteTraffic.free,
        RouteTraffic.slow,
        RouteTraffic.heavy,
        RouteTraffic.jam,
      ],
    );
    final data = _navigationData(
      preparedRoute: route,
      remainingMeters: route.totalDistance,
    );
    final strip = find.descendant(
      of: find.byType(NavigationBottomBar),
      matching: find.byWidgetPredicate(
        (widget) => widget is CustomPaint && widget.size.height == 9,
      ),
    );
    await _pumpOverlay(tester, data);
    expect(
      strip,
      paints
        ..rect()
        ..rect(color: const Color(0xff529e0a))
        ..rect(color: const Color(0xffad9000))
        ..rect(color: const Color(0xffc7430f))
        ..rect(color: const Color(0xff761b04)),
    );

    await _pumpOverlay(tester, data, brightness: Brightness.dark);
    await tester.pumpAndSettle();
    expect(
      strip,
      paints
        ..rect()
        ..rect(color: Color(RouteTraffic.free.argb))
        ..rect(color: Color(RouteTraffic.slow.argb))
        ..rect(color: Color(RouteTraffic.heavy.argb))
        ..rect(color: const Color(0xffbd7956)),
    );
  });

  testWidgets('close control keeps a full-sized target and confirms stopping', (
    tester,
  ) async {
    var stopped = false;
    await _pumpOverlay(
      tester,
      _navigationData(),
      onFinish: () {
        stopped = true;
      },
    );

    final close = find.byTooltip(AppStrings.ru.finish);
    expect(tester.getSize(close).shortestSide, greaterThanOrEqualTo(48));
    await tester.tap(close);
    await tester.pumpAndSettle();

    expect(find.text(AppStrings.ru.finishConfirmTitle), findsOneWidget);
    expect(stopped, isFalse);
    await tester.tap(find.widgetWithText(FilledButton, AppStrings.ru.finish));
    await tester.pumpAndSettle();
    expect(stopped, isTrue);
  });

  testWidgets('speed badge above the map highlights speed above 90 km/h', (
    tester,
  ) async {
    await _pumpOverlay(tester, _navigationData(speedKmh: 91));

    final speedText = tester.widget<Text>(find.text('91'));
    expect(speedText.style?.color, Colors.red.shade600);
    expect(find.bySemanticsLabel('91 км/ч'), findsOneWidget);
  });

  testWidgets('long navigation stats wrap on narrow screens with large text', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(280, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await _pumpOverlay(
      tester,
      _navigationData(
        remainingMeters: 9999,
        remainingSeconds: 35400,
        speedKmh: 999,
      ),
      textScaler: const TextScaler.linear(2),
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
    expect(
      tester.getCenter(find.text('9 ч 50 мин')).dy,
      lessThan(tester.getCenter(find.text('10 км')).dy),
    );
  });
}

NavigationData _navigationData({
  double remainingMeters = 1600,
  int remainingSeconds = 900,
  double speedKmh = 40,
  NavTurn? nextTurn,
  bool isOffRoute = false,
  bool isRecalculating = false,
  PreparedRoute? preparedRoute,
}) => NavigationData(
  zoneId: 1,
  route: const [],
  preparedRoute: preparedRoute,
  remainingMeters: remainingMeters,
  remainingSeconds: remainingSeconds,
  speedKmh: speedKmh,
  currentPosition: const Point(latitude: 0, longitude: 0),
  heading: 0,
  nextTurn: nextTurn,
  isOffRoute: isOffRoute,
  isRecalculating: isRecalculating,
);

Future<void> _pumpOverlay(
  WidgetTester tester,
  NavigationData data, {
  TextScaler textScaler = TextScaler.noScaling,
  VoidCallback? onFinish,
  Brightness brightness = Brightness.light,
}) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        l10nProvider.overrideWithValue(AppStrings.ru),
        navigationProvider.overrideWith(() => _TestNavigationNotifier(data)),
      ],
      child: MaterialApp(
        theme: ThemeData(brightness: brightness),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(textScaler: textScaler),
          child: child!,
        ),
        home: Scaffold(
          body: Column(
            children: [
              const Row(children: [Expanded(child: NavigationTurnCard())]),
              const NavigationSpeed(),
              NavigationBottomBar(onFinish: onFinish ?? () {}),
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
