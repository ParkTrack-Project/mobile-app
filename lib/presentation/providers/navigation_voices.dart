import 'dart:math';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/storage/settings_storage.dart';
import '../../core/utils/nav_math.dart';
import 'settings_provider.dart';

enum NavigationVoice {
  dmitry('Дмитрий', 'Dmitry'),
  dispatch('Станислав', 'Stanislav');

  const NavigationVoice(this.ru, this.en);
  final String ru;
  final String en;
  String label(bool russian) => russian ? ru : '$en (Russian)';

  static const events = {
    'start': 3,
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
    'lost': 1,
    'recovered': 1,
    'stopped': 1,
  };

  String clip(String cue, int variant) {
    if (this == dmitry) return cue;
    return '${name}_$cue${events.containsKey(cue) ? '_$variant' : ''}';
  }

  Iterable<String> get recordings sync* {
    for (final event in events.keys) {
      if (this == dmitry &&
          !const {'start', 'changed', 'arrived'}.contains(event)) {
        continue;
      }
      for (var i = 0; i < (this == dmitry ? 1 : events[event]!); i++) {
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

  static List<NavigationVoice> available(Set<String> assets) {
    final complete = values
        .skip(1)
        .where(
          (voice) => voice.recordings.every(
            (clip) => assets.contains('assets/voice/ru/$clip.mp3'),
          ),
        )
        .toList();
    return complete.isEmpty ? const [dmitry] : complete;
  }
}

class VoiceVariants {
  final _last = <(NavigationVoice, String), int>{};
  final _random = Random();

  String next(NavigationVoice voice, String cue) {
    if (!NavigationVoice.events.containsKey(cue)) return voice.clip(cue, 0);
    final count = NavigationVoice.events[cue]!;
    if (count == 1 || voice == NavigationVoice.dmitry) {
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
        choices: [NavigationVoice.dmitry],
        selected: NavigationVoice.dmitry,
      )) {
    _load();
  }
  final SettingsStorage storage;
  Future<void> _write = Future.value();

  Future<void> _load() async {
    final manifest = await AssetManifest.loadFromAssetBundle(rootBundle);
    final choices = NavigationVoice.available(manifest.listAssets().toSet());
    if (!mounted || choices.first == NavigationVoice.dmitry) return;
    String? saved;
    try {
      saved = await storage.getVoiceName();
    } on PlatformException {
      // Use the first installed pack.
    } on MissingPluginException {
      // Storage is unavailable in some test hosts.
    }
    if (!mounted) return;
    state = (
      choices: choices,
      selected: choices.firstWhere(
        (v) => v.name == saved,
        orElse: () => choices.first,
      ),
    );
  }

  Future<void> select(NavigationVoice voice) {
    if (!state.choices.contains(voice) || voice == state.selected) {
      return Future.value();
    }
    state = (choices: state.choices, selected: voice);
    final save = _write.then((_) => storage.saveVoiceName(voice.name));
    _write = save.catchError((Object _) {});
    return save;
  }
}

final voiceSelectionProvider = StateNotifierProvider<VoiceSelection, VoiceMenu>(
  (ref) => VoiceSelection(ref.watch(settingsStorageProvider)),
);
