import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:mobile/core/storage/settings_storage.dart';
import 'package:mobile/core/utils/nav_math.dart';
import 'package:mobile/domain/models/zone.dart';
import 'package:mobile/presentation/providers/voice_events.dart';
import 'package:mobile/presentation/providers/navigation_provider.dart';
import 'package:mobile/presentation/providers/navigation_voices.dart';
import 'package:mobile/presentation/providers/settings_provider.dart';
import 'package:mobile/presentation/providers/voice_guidance.dart';
import 'package:mobile/presentation/screens/profile/profile_screen.dart';
import 'package:yandex_mapkit/yandex_mapkit.dart';

class _Storage extends SettingsStorage {
  bool enabled = true;
  String? savedVoice;
  @override
  Future<String?> getVoiceName() async => savedVoice;
  @override
  Future<void> saveVoiceName(String name) async => savedVoice = name;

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
  test('shared recording sheet matches app and omits informal greeting', () {
    final sheet = File(
      'distribution/releases/2.1.0/cues.tsv',
    ).readAsLinesSync();
    expect(sheet, hasLength(58));
    for (final voice in NavigationVoice.values) {
      expect(
        sheet.map((line) => '${voice.name}_${line.split('\t').first}'),
        unorderedEquals(voice.recordings.map((name) => '$name.mp3')),
      );
    }
    expect(sheet.join(), isNot(contains('Ну что')));
  });
  final time = DateTime.utc(2026, 12, 18);
  Zone zone({int free = 4, int age = 0, int id = 1}) => Zone(
    zoneId: id,
    zoneType: ZoneType.standard,
    capacity: 10,
    freeCount: free,
    confidence: 1,
    pay: 0,
    geometry: const [Point(latitude: 60, longitude: 30.0002)],
    occupancyUpdatedAt: time.subtract(Duration(seconds: age)),
  );
  test('parking availability ignores stale observations and forecasts', () {
    final events = VoiceEvents();
    expect(events.update(fix(200), time, () => [zone(age: 61)]), isNull);
    expect(
      events.update(fix(200), time, () => [zone().copyWith(forecastFor: time)]),
      isNull,
    );
    expect(events.update(fix(200), time, () => [zone()]), 'available');
    expect(events.update(fix(200), time, () => [zone()]), isNull);
    expect(events.update(fix(200), time, () => [zone(free: 0)]), 'full');
    expect(
      events.update(fix(200), time, () => [zone(free: 0), zone(id: 2)]),
      'nearby',
    );
  });
  test('parking side is relative to the final approach, else neutral', () {
    const nav = NavigationData(
      zoneId: 1,
      route: [Point(latitude: 59.999, longitude: 30), point],
      remainingMeters: 85,
      remainingSeconds: 18,
      speedKmh: 18,
      currentPosition: point,
      heading: 0,
      isSnapped: true,
    );
    expect(VoiceEvents().update(nav, time, () => [zone()]), 'parkingRight');
    expect(VoiceEvents().update(nav, time, () => []), 'parking');
    expect(
      VoiceEvents().update(
        nav,
        time,
        () => [
          zone().copyWith(geometry: [point]),
        ],
      ),
      'parking',
    );
  });
  test('GPS transitions are silent, maneuvers take priority', () {
    final events = VoiceEvents();
    for (var i = 0; i < 5; i++) {
      final at = time.add(Duration(seconds: 20 * i));
      expect(
        events.update(fix(200, uncertain: true), at, () => [zone()]),
        isNull,
      );
      expect(events.update(fix(200), at, () => []), isNull);
    }
    expect(
      events.update(fix(200, rerouting: true), time, () => []),
      'rerouting',
    );
    expect(events.update(fix(200, rerouting: true), time, () => []), isNull);
    expect(
      events.update(fix(200), time, () => [zone()], maneuver: 'right_200'),
      'right_200',
    );
    expect(events.alternatives(fix(20), time, faster: true), isNull);
    expect(events.alternatives(fix(200), time, faster: true), 'faster');
  });
  test(
    'restores the selected voice and falls back to Oleg for obsolete names',
    () async {
      final storage = _Storage()..savedVoice = 'dmitry';
      final menu = VoiceSelection(storage);
      expect(menu.state.selected, NavigationVoice.oleg);
      expect(menu.state.choices.first, NavigationVoice.oleg);
      await Future<void>.delayed(Duration.zero);
      expect(menu.state.selected, NavigationVoice.oleg);
      await menu.select(NavigationVoice.mark);
      menu.dispose();
      final restored = VoiceSelection(storage);
      await Future<void>.delayed(Duration.zero);
      expect(restored.state.selected, NavigationVoice.mark);
      restored.dispose();
    },
  );

  test('event lines rotate but turn commands do not', () {
    final variants = VoiceVariants();
    for (final voice in NavigationVoice.values) {
      for (final event in NavigationVoice.events.keys) {
        String? previous;
        for (var i = 0; i < 20; i++) {
          final clip = variants.next(voice, event);
          expect(voice.recordings, contains(clip));
          if (NavigationVoice.events[event]! > 1) expect(clip, isNot(previous));
          previous = clip;
        }
      }
      expect(variants.next(voice, 'right_200'), '${voice.name}_right_200');
    }
  });

  test('every installed voice has a complete offline pack', () {
    final files = Directory('assets/voice/ru').listSync().whereType<File>();
    final names = files.map((file) => file.path.replaceAll('\\', '/')).toSet();
    final expected = {
      for (final voice in NavigationVoice.values)
        for (final clip in voice.recordings) 'assets/voice/ru/$clip.mp3',
    };
    expect(names, expected);
    for (final file in files) {
      expect(file.lengthSync(), greaterThan(1000));
    }
  });
  test('guidance defaults on and preserves explicit opt-out', () async {
    FlutterSecureStorage.setMockInitialValues({});
    expect(SettingsState(themeMode: ThemeMode.system).voiceGuidance, isTrue);
    expect(await SettingsStorage().getVoiceGuidance(), isTrue);
    await SettingsStorage().saveVoiceGuidance(false);
    expect(await SettingsStorage().getVoiceGuidance(), isFalse);
    await SettingsStorage().saveVoiceGuidance(true);
    expect(await SettingsStorage().getVoiceGuidance(), isTrue);
  });
  testWidgets('voice is on by default and selectable on a narrow screen', (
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
    expect(find.text('Голос'), findsOneWidget);
    await tester.tap(find.text('Голосовые подсказки'));
    await tester.pumpAndSettle();
    expect(find.text('Голос'), findsNothing);
    await tester.tap(find.text('Голосовые подсказки'));
    await tester.pumpAndSettle();
    expect(storage.enabled, isTrue);
    await tester.tap(find.text('Голос'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('Прослушать пример'), findsNWidgets(4));
    for (final label in ['Олег', 'Денис', 'Марк', 'Максим']) {
      expect(find.text(label), findsWidgets);
    }
    await tester.tap(find.text('Максим'));
    await tester.pumpAndSettle();
    expect(storage.savedVoice, 'maxim');
    expect(find.text('Максим'), findsOneWidget);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Голосовые подсказки'));
    await tester.pumpAndSettle();
    expect(find.text('Голос'), findsNothing);
    expect(storage.enabled, isFalse);
  });
}
