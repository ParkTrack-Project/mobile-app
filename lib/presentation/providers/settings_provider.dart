import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/utils/browser_locale.dart';
import '../../core/storage/settings_storage.dart';

class SettingsState {
  final ThemeMode themeMode;
  final Locale? locale;
  final bool trafficLayerVisible;
  final bool voiceGuidance;
  final bool navigationMarkerLights;

  SettingsState({
    required this.themeMode,
    this.locale,
    this.trafficLayerVisible = false,
    this.voiceGuidance = false,
    this.navigationMarkerLights = true,
  });

  SettingsState copyWith({
    ThemeMode? themeMode,
    Locale? locale,
    bool clearLocale = false,
    bool? trafficLayerVisible,
    bool? voiceGuidance,
    bool? navigationMarkerLights,
  }) {
    return SettingsState(
      themeMode: themeMode ?? this.themeMode,
      locale: clearLocale ? null : (locale ?? this.locale),
      trafficLayerVisible: trafficLayerVisible ?? this.trafficLayerVisible,
      voiceGuidance: voiceGuidance ?? this.voiceGuidance,
      navigationMarkerLights:
          navigationMarkerLights ?? this.navigationMarkerLights,
    );
  }
}

class SettingsNotifier extends StateNotifier<SettingsState> {
  final SettingsStorage _storage;
  static const _channel = MethodChannel('com.parktrack.mobile/mapkit');
  int _languageGeneration = 0;
  int _themeGeneration = 0;
  Future<void> _pendingThemeSave = Future<void>.value();
  Future<void> _pendingNavigationSave = Future<void>.value();
  int _trafficGeneration = 0;
  int _markerGeneration = 0;
  int _voiceGeneration = 0;

  SettingsNotifier(this._storage)
    : super(SettingsState(themeMode: ThemeMode.system)) {
    _loadSettings();
    _loadNavigationSettings();
    _loadVoiceGuidance();
  }

  Future<void> _loadVoiceGuidance() async {
    final generation = _voiceGeneration;
    try {
      final enabled = await _storage.getVoiceGuidance();
      if (mounted && generation == _voiceGeneration) {
        state = state.copyWith(voiceGuidance: enabled);
      }
    } on PlatformException {
      // Keep guidance off if storage is unavailable.
    } on MissingPluginException {
      // No platform storage.
    }
  }

  Future<void> setVoiceGuidance(bool enabled) {
    _voiceGeneration++;
    state = state.copyWith(voiceGuidance: enabled);
    return _saveNavigationSetting(() => _storage.saveVoiceGuidance(enabled));
  }

  Future<void> _loadNavigationSettings() async {
    final trafficGeneration = _trafficGeneration;
    final markerGeneration = _markerGeneration;
    try {
      final values = await Future.wait([
        _storage.getTrafficLayerVisible(),
        _storage.getNavigationMarkerLights(),
      ]);
      if (!mounted) return;
      state = state.copyWith(
        trafficLayerVisible: trafficGeneration == _trafficGeneration
            ? values[0]
            : null,
        navigationMarkerLights: markerGeneration == _markerGeneration
            ? values[1]
            : null,
      );
    } on PlatformException {
      // Keep defaults if protected storage is unavailable.
    } on MissingPluginException {
      // Keep defaults when no storage plugin is registered.
    }
  }

  Future<void> setTrafficLayerVisible(bool visible) {
    _trafficGeneration++;
    state = state.copyWith(trafficLayerVisible: visible);
    return _saveNavigationSetting(
      () => _storage.saveTrafficLayerVisible(visible),
    );
  }

  Future<void> setNavigationMarkerLights(bool enabled) {
    _markerGeneration++;
    state = state.copyWith(navigationMarkerLights: enabled);
    return _saveNavigationSetting(
      () => _storage.saveNavigationMarkerLights(enabled),
    );
  }

  Future<void> _saveNavigationSetting(Future<void> Function() write) {
    final save = _pendingNavigationSave.then((_) => write());
    _pendingNavigationSave = save.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    return save;
  }

  Future<void> _loadSettings() async {
    final languageGeneration = _languageGeneration;
    final themeGeneration = _themeGeneration;
    final themeFuture = _storage.getThemeMode();
    final languageFuture = _storage.getLanguage();
    final theme = await themeFuture;
    String? lang = await languageFuture;

    if (lang == null) {
      final browserLang = detectBrowserLanguage();
      if (browserLang != null) {
        if (browserLang.startsWith('ru')) {
          lang = 'ru';
        } else {
          lang = 'en';
        }
      }
    }

    if (!mounted) return;
    final themeMode = themeGeneration == _themeGeneration
        ? theme
        : state.themeMode;
    if (languageGeneration != _languageGeneration) {
      state = state.copyWith(themeMode: themeMode);
      return;
    }
    if (lang != null) {
      _setMapKitLocale(lang);
    }
    state = state.copyWith(
      themeMode: themeMode,
      locale: lang != null ? Locale(lang) : null,
    );
  }

  Future<void> setThemeMode(ThemeMode mode) {
    _themeGeneration++;
    state = state.copyWith(themeMode: mode);
    final save = _pendingThemeSave.then((_) => _storage.saveThemeMode(mode));
    _pendingThemeSave = save.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    return save;
  }

  Future<void> setLanguage(String? languageCode) async {
    _languageGeneration++;
    state = state.copyWith(
      locale: languageCode != null ? Locale(languageCode) : null,
      clearLocale: languageCode == null,
    );
    await _storage.saveLanguage(languageCode);
    if (languageCode != null) {
      _setMapKitLocale(languageCode);
    }
  }

  Future<void> setLocale(Locale locale) => setLanguage(locale.languageCode);

  Future<void> _setMapKitLocale(String lang) async {
    try {
      // MapKit uses language codes like "ru_RU" or "en_US"
      final mapLocale = lang == 'ru' ? 'ru_RU' : 'en_US';
      await _channel.invokeMethod('setLocale', {'locale': mapLocale});
    } catch (_) {}
  }
}

final settingsStorageProvider = Provider((ref) => SettingsStorage());

final settingsProvider = StateNotifierProvider<SettingsNotifier, SettingsState>(
  (ref) {
    return SettingsNotifier(ref.watch(settingsStorageProvider));
  },
);
