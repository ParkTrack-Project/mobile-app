import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile/core/storage/settings_storage.dart';
import 'package:mobile/presentation/providers/settings_provider.dart';

class _DelayedSettingsStorage extends SettingsStorage {
  final saveCompleter = Completer<void>();
  final themeWrite = Completer<void>();
  final themeRead = Completer<ThemeMode>();
  final savedThemes = <ThemeMode>[];
  String? savedLanguage;
  bool trafficVisible = true;
  bool markerLights = true;
  bool voice = false;

  @override
  Future<bool> getVoiceGuidance() async => voice;

  @override
  Future<void> saveVoiceGuidance(bool enabled) async => voice = enabled;

  @override
  Future<bool> getTrafficLayerVisible() async => trafficVisible;

  @override
  Future<bool> getNavigationMarkerLights() async => markerLights;

  @override
  Future<void> saveTrafficLayerVisible(bool visible) async {
    trafficVisible = visible;
  }

  @override
  Future<void> saveNavigationMarkerLights(bool enabled) async {
    markerLights = enabled;
  }

  @override
  Future<ThemeMode> getThemeMode() => themeRead.future;

  @override
  Future<void> saveThemeMode(ThemeMode mode) async {
    savedThemes.add(mode);
    await themeWrite.future;
  }

  @override
  Future<String?> getLanguage() async => null;

  @override
  Future<void> saveLanguage(String? languageCode) async {
    savedLanguage = languageCode;
    await saveCompleter.future;
  }
}

void main() {
  test(
    'loads the existing traffic preference and restores marker choice',
    () async {
      final storage = _DelayedSettingsStorage()
        ..themeRead.complete(ThemeMode.system);
      final notifier = SettingsNotifier(storage);
      await Future<void>.delayed(Duration.zero);
      expect(notifier.state.trafficLayerVisible, isTrue);
      expect(notifier.state.navigationMarkerLights, isTrue);
      await Future.wait([
        notifier.setTrafficLayerVisible(false),
        notifier.setNavigationMarkerLights(false),
        notifier.setVoiceGuidance(true),
      ]);
      notifier.dispose();
      final reloaded = SettingsNotifier(storage);
      await Future<void>.delayed(Duration.zero);
      expect(reloaded.state.trafficLayerVisible, isFalse);
      expect(reloaded.state.navigationMarkerLights, isFalse);
      expect(reloaded.state.voiceGuidance, isTrue);
      reloaded.dispose();
    },
  );
  test('updates locale before persistence completes', () async {
    final storage = _DelayedSettingsStorage()
      ..themeRead.complete(ThemeMode.system);
    final notifier = SettingsNotifier(storage);
    await Future<void>.delayed(Duration.zero);

    final pendingSave = notifier.setLanguage('en');

    expect(notifier.state.locale, const Locale('en'));
    expect(storage.savedLanguage, 'en');
    storage.saveCompleter.complete();
    await pendingSave;
    notifier.dispose();
  });

  test(
    'applies theme immediately and persists rapid changes in order',
    () async {
      final storage = _DelayedSettingsStorage();
      final notifier = SettingsNotifier(storage);

      final dark = notifier.setThemeMode(ThemeMode.dark);
      expect(notifier.state.themeMode, ThemeMode.dark);
      final light = notifier.setThemeMode(ThemeMode.light);
      expect(notifier.state.themeMode, ThemeMode.light);

      storage.themeRead.complete(ThemeMode.system);
      await Future<void>.delayed(Duration.zero);
      expect(notifier.state.themeMode, ThemeMode.light);
      expect(storage.savedThemes, [ThemeMode.dark]);

      storage.themeWrite.complete();
      await Future.wait([dark, light]);
      expect(storage.savedThemes, [ThemeMode.dark, ThemeMode.light]);
      notifier.dispose();
    },
  );
}
