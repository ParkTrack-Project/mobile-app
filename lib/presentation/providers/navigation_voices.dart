import 'dart:math';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/storage/settings_storage.dart';
import '../../core/utils/nav_math.dart';
import 'settings_provider.dart';

enum NavigationVoice {
  oleg('Олег', 'Oleg'),
  denis('Денис', 'Denis'),
  mark('Марк', 'Mark'),
  maxim('Максим', 'Maxim');

  const NavigationVoice(this.ru, this.en);
  final String ru;
  final String en;
  String label(bool russian) => russian ? ru : '$en (Russian)';

  static const defaultVoice = oleg;

  static const events = {
    'start': 2,
    'rerouting': 3,
    'changed': 1,
    'arrived': 5,
    'parking': 1,
    'parkingRight': 1,
    'parkingLeft': 1,
    'available': 2,
    'full': 1,
    'nearby': 1,
    'traffic': 1,
    'trafficAlternative': 1,
    'faster': 1,
    'stopped': 1,
  };

  String clip(String cue, int variant) {
    return '${name}_$cue${events.containsKey(cue) ? '_$variant' : ''}';
  }

  Iterable<String> get recordings sync* {
    for (final event in events.keys) {
      for (var i = 0; i < events[event]!; i++) {
        yield clip(event, i);
      }
    }
    for (final turn in TurnDirection.values) {
      if (turn == TurnDirection.arrive) continue;
      for (final distance in ['', '_50', '_100', '_200', '_300', '_500']) {
        yield clip('${turn.name}$distance', 0);
      }
    }
  }
}

class VoiceVariants {
  final _last = <(NavigationVoice, String), int>{};
  final _random = Random();

  String next(NavigationVoice voice, String cue) {
    if (!NavigationVoice.events.containsKey(cue)) return voice.clip(cue, 0);
    final count = NavigationVoice.events[cue]!;
    if (count == 1) {
      return voice.clip(cue, 0);
    }
    final key = (voice, cue);
    final last = _last[key];
    final index = last == null
        ? _random.nextInt(count)
        : (last + 1 + _random.nextInt(count - 1)) % count;
    _last[key] = index;
    return voice.clip(cue, index);
  }
}

typedef VoiceMenu = ({List<NavigationVoice> choices, NavigationVoice selected});

class VoiceSelection extends StateNotifier<VoiceMenu> {
  VoiceSelection(this.storage)
    : super(const (
        choices: NavigationVoice.values,
        selected: NavigationVoice.defaultVoice,
      )) {
    _load();
  }
  final SettingsStorage storage;
  bool _selectionMade = false;
  Future<void> _write = Future.value();

  Future<void> _load() async {
    String? saved;
    try {
      saved = await storage.getVoiceName();
    } on PlatformException {
      // Use the default voice.
    } on MissingPluginException {
      // Storage is unavailable in some test hosts.
    }
    if (!mounted || _selectionMade) return;
    final choices = state.choices;
    state = (
      choices: choices,
      selected: choices.firstWhere(
        (v) => v.name == saved,
        orElse: () => NavigationVoice.defaultVoice,
      ),
    );
  }

  Future<void> select(NavigationVoice voice) {
    _selectionMade = true;
    state = (choices: state.choices, selected: voice);
    final save = _write.then((_) => storage.saveVoiceName(voice.name));
    _write = save.catchError((Object _) {});
    return save;
  }
}

final voiceSelectionProvider = StateNotifierProvider<VoiceSelection, VoiceMenu>(
  (ref) => VoiceSelection(ref.watch(settingsStorageProvider)),
);
