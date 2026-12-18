import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

class SettingsStorage {
  static const _keyTheme = 'app_theme';
  static const _keyLanguage = 'app_language';
  static const _storage = FlutterSecureStorage(
    aOptions: AndroidOptions(encryptedSharedPreferences: true),
  );

  Future<void> saveThemeMode(ThemeMode mode) =>
      _storage.write(key: _keyTheme, value: mode.name);

  Future<ThemeMode> getThemeMode() async {
    final value = await _storage.read(key: _keyTheme);
    return ThemeMode.values.firstWhere(
      (e) => e.name == value,
      orElse: () => ThemeMode.system,
    );
  }

  Future<void> saveLanguage(String? languageCode) async {
    if (languageCode == null) {
      await _storage.delete(key: _keyLanguage);
    } else {
      await _storage.write(key: _keyLanguage, value: languageCode);
    }
  }

  Future<String?> getLanguage() => _storage.read(key: _keyLanguage);

  Future<bool> getTrafficLayerVisible() async =>
      await _storage.read(key: 'traffic_layer_visible') == 'true';

  Future<void> saveTrafficLayerVisible(bool visible) =>
      _storage.write(key: 'traffic_layer_visible', value: visible.toString());

  Future<String?> getVoiceName() => _storage.read(key: 'navigation_voice');

  Future<void> saveVoiceName(String name) =>
      _storage.write(key: 'navigation_voice', value: name);

  Future<bool> getVoiceGuidance() async =>
      await _storage.read(key: 'voice_guidance') != 'false';

  Future<void> saveVoiceGuidance(bool enabled) =>
      _storage.write(key: 'voice_guidance', value: enabled.toString());

  Future<bool> getNavigationMarkerLights() async =>
      await _storage.read(key: 'navigation_marker_lights') != 'false';

  Future<void> saveNavigationMarkerLights(bool enabled) => _storage.write(
    key: 'navigation_marker_lights',
    value: enabled.toString(),
  );

  Future<String?> readSearchHistory() => _storage.read(key: 'search_history');

  Future<void> saveSearchHistory(String value) =>
      _storage.write(key: 'search_history', value: value);
}
