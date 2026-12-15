import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile/core/storage/settings_storage.dart';
import 'package:mobile/core/utils/nav_math.dart';
import 'package:mobile/presentation/providers/navigation_provider.dart';
import 'package:mobile/presentation/providers/settings_provider.dart';
import 'package:mobile/presentation/providers/voice_guidance.dart';
import 'package:mobile/presentation/screens/profile/profile_screen.dart';
import 'package:yandex_mapkit/yandex_mapkit.dart';

class _Storage extends SettingsStorage {
  bool enabled = false;
  @override
  Future<bool> getVoiceGuidance() async => enabled;
  @override
  Future<void> saveVoiceGuidance(bool value) async => enabled = value;
  @override
  Future<ThemeMode> getThemeMode() async => ThemeMode.system;
  @override
  Future<String?> getLanguage() async => 'ru';
}

void main() {
  const point = Point(latitude: 60, longitude: 30);
  NavigationData fix(
    double meters, {
    int index = 1,
    bool uncertain = false,
    bool rerouting = false,
    double speed = 36,
    List<Point> route = const [point],
  }) => NavigationData(
    zoneId: 1,
    route: route,
    remainingMeters: meters + 100,
    remainingSeconds: 30,
    speedKmh: speed,
    currentPosition: point,
    heading: 0,
    locationUncertain: uncertain,
    isRecalculating: rerouting,
    isSnapped: true,
    nextTurn: NavTurn(TurnDirection.right, meters, pointIndex: index),
  );

  test(
    'one warning and one action, even across GPS jitter and consecutive right turns',
    () {
      final cues = VoiceCues();
      expect(cues.update(fix(900)), 'start');
      expect(cues.update(fix(500)), 'right_500');
      for (final d in [510.0, 500.0, 300.0, 200.0, 100.0]) {
        expect(cues.update(fix(d)), isNull);
      }
      expect(cues.update(fix(28)), 'right');
      expect(cues.update(fix(26)), isNull);
      expect(cues.update(fix(26, index: 2)), 'right');
    },
  );
  test('pauses on unreliable positions and resets on route changes', () {
    final cues = VoiceCues();
    expect(cues.update(fix(200, uncertain: true)), isNull);
    expect(cues.update(fix(200, rerouting: true)), isNull);
    expect(cues.update(fix(200)), 'right_200');
    expect(cues.update(fix(900, route: [point])), 'changed');
    cues.reset();
    expect(cues.update(fix(900)), 'start');
  });
  test('urgent turns take priority over start and adapt to speed', () {
    expect(VoiceCues().update(fix(75, speed: 100)), 'right');
    expect(VoiceCues().update(fix(50, speed: 18)), 'right_50');
  });
  test('every supported cue has an offline recording', () {
    final expected = {
      'start',
      'changed',
      'arrived',
      for (final turn in TurnDirection.values)
        if (turn != TurnDirection.arrive)
          for (final suffix in ['', '_50', '_100', '_200', '_300', '_500'])
            '${turn.name}$suffix',
    };
    final files = Directory('assets/voice/ru').listSync().whereType<File>();
    expect(
      files.map((f) => f.uri.pathSegments.last),
      unorderedEquals(expected.map((key) => '$key.mp3')),
    );
    for (final file in files) {
      expect(file.lengthSync(), greaterThan(1000));
    }
  });
  testWidgets('voice is opt-in, persisted and selectable on a narrow screen', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(320, 700));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final storage = _Storage();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [settingsStorageProvider.overrideWithValue(storage)],
        child: const MaterialApp(home: NavigationSettingsPage()),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Голос'), findsNothing);
    await tester.tap(find.text('Голосовые подсказки'));
    await tester.pumpAndSettle();
    expect(storage.enabled, isTrue);
    await tester.tap(find.text('Голос'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('Прослушать пример'), findsOneWidget);
    await tester.tap(find.text('Дмитрий').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Голосовые подсказки'));
    await tester.pumpAndSettle();
    expect(find.text('Голос'), findsNothing);
    expect(storage.enabled, isFalse);
  });
}
