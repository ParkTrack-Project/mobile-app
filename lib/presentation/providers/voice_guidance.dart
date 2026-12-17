import 'dart:async';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/utils/nav_math.dart';
import 'navigation_provider.dart';
import 'settings_provider.dart';
import 'navigation_voices.dart';
import 'voice_events.dart';
import 'zones_provider.dart';
import 'time_selector_provider.dart';
import '../../domain/models/zone.dart';

/// One advance warning and one action per turn, even with noisy GPS fixes.
class VoiceCues {
  final _warned = <int>{};
  final _spoken = <int>{};
  Object? _route;
  bool _paused = false;

  void reset() {
    _route = null;
    _paused = false;
    _warned.clear();
    _spoken.clear();
  }

  bool get paused => _paused;

  String? update(NavigationData nav) {
    _paused =
        nav.locationUncertain ||
        nav.isOffRoute ||
        nav.isRecalculating ||
        nav.distanceToRouteStart != null;
    if (_paused) return null;
    final changed = !identical(_route, nav.route);
    final first = _route == null;
    if (changed) {
      reset();
      _route = nav.route;
    }
    final turn = nav.nextTurn;
    if (turn != null && turn.direction != TurnDirection.arrive) {
      final index = turn.pointIndex ?? -1;
      final distance = turn.distanceMeters;
      final speed = nav.speedAvailable ? nav.speedKmh / 3.6 : 0.0;
      // Give the driver about three seconds at road speed.
      final now = (speed * 3).clamp(20.0, 95.0);
      if (!_spoken.contains(index) && distance <= now) {
        _spoken.add(index);
        return turn.direction.name;
      }
      if (!_warned.contains(index) && !_spoken.contains(index)) {
        for (final meters in const [50, 100, 200, 300, 500]) {
          // Leave time to finish the advance message before the action.
          if (distance < now + speed * 4 ||
              distance < meters * .85 ||
              distance > meters * 1.1) {
            continue;
          }
          _warned.add(index);
          return '${turn.direction.name}_$meters';
        }
      }
      if (distance < now + speed * 3) return null;
    }
    if (changed && !nav.hasArrived) return first ? 'start' : 'changed';
    return null;
  }
}

class VoiceGuidance {
  VoiceGuidance(this.zones);
  final List<Zone> Function() zones;
  final _cues = VoiceCues();
  VoiceEvents _events = VoiceEvents();

  void alternatives(NavigationData nav, {required bool faster}) {
    if (selected != NavigationVoice.dispatch) return;
    final now = DateTime.now();
    final cue = _events.alternatives(nav, now, faster: faster);
    if (cue != null) {
      _events.mark(now);
      _play(variants.next(selected, cue));
    }
  }

  AudioPlayer? _player;
  Future<void> _pending = Future.value();
  int _revision = 0;

  final variants = VoiceVariants();
  NavigationVoice selected = NavigationVoice.dmitry;

  void preview(NavigationVoice voice) => _play(
    voice.clip(voice == NavigationVoice.dmitry ? 'right_200' : 'start', 0),
  );

  void update(
    NavigationData? nav, {
    bool arrived = false,
    bool stopped = false,
  }) {
    if (nav == null) {
      _cues.reset();
      _events = VoiceEvents();
      final end = arrived
          ? 'arrived'
          : stopped && selected == NavigationVoice.dispatch
          ? 'stopped'
          : null;
      _play(end == null ? null : variants.next(selected, end));
      return;
    }
    final wasPaused = _cues.paused;
    final now = DateTime.now();
    final command = _cues.update(nav);
    final cue = selected == NavigationVoice.dispatch
        ? _events.update(nav, now, zones, maneuver: command)
        : command;
    if (cue != null) {
      _events.mark(now);
      _play(variants.next(selected, cue));
    } else if (!wasPaused && _cues.paused) {
      _play(null);
    }
  }

  // Serialize player commands, dropping stale prompts while assets load.
  void _play(String? name) {
    final revision = ++_revision;
    _pending = _pending.then((_) async {
      if (revision != _revision) return;
      try {
        await _player?.stop();
        if (name == null || revision != _revision) return;
        final player = _player ??= AudioPlayer();
        if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
          await player.setAudioContext(
            AudioContext(
              android: const AudioContextAndroid(
                usageType: AndroidUsageType.media,
                contentType: AndroidContentType.speech,
                audioFocus: AndroidAudioFocus.gainTransientMayDuck,
              ),
            ),
          );
        }
        await player.setSource(AssetSource('voice/ru/$name.mp3'));
        if (revision == _revision) await player.resume();
      } catch (error) {
        debugPrint('Navigation voice unavailable: $error');
      }
    });
  }

  void dispose() {
    _revision++;
    unawaited(_pending.then((_) => _player?.dispose()));
  }
}

final voiceGuidanceProvider = Provider<VoiceGuidance>((ref) {
  final voice = VoiceGuidance(() {
    if (ref.read(timeSelectorProvider) != const TimeMode.now()) return const [];
    return ref.read(rawZonesProvider).asData?.value ?? const [];
  });
  ref.onDispose(voice.dispose);
  ref.listen(
    voiceSelectionProvider,
    (_, menu) => voice.selected = menu.selected,
    fireImmediately: true,
  );
  ref.listen(settingsProvider.select((s) => s.voiceGuidance), (_, enabled) {
    voice.update(enabled ? ref.read(navigationProvider) : null);
  });
  ref.listen(navigationProvider, (previous, nav) {
    if (!ref.read(settingsProvider).voiceGuidance) return;
    voice.update(
      nav,
      stopped: previous != null && nav == null,
      arrived:
          nav == null &&
          ref.read(navigationProvider.notifier).completedByArrival,
    );
  });
  return voice;
});
