import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:math' as math;

import 'package:archive/archive.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:package_info_plus/package_info_plus.dart';

import 'diagnostic_storage.dart';
import 'navigation_trace.dart';
import 'preferred_location_service.dart';

typedef SavedTrip = ({String id, int bytes, bool complete});

class NavigationRecorder extends ChangeNotifier {
  NavigationRecorder(this.storage);

  static final instance = NavigationRecorder(DiagnosticStorage());
  static const _flushInterval = Duration(seconds: 2);
  static const _bufferLimit = 1024 * 1024;
  final DiagnosticStorage storage;
  final _clock = Stopwatch();
  final _buffer = StringBuffer();
  final _sampleTimes = <String, int>{};
  final _dropped = <String, int>{};
  final _rawTimes = <String, Queue<int>>{};
  final _lastRawMeasurement = <String, int>{};
  final _providers = <String, bool>{};
  final _acceptedTimes = Queue<int>();
  Map<String, Object?>? _latestRaw;
  Map<String, Object?>? _latestAccepted;
  Map<String, Object?>? _navigation;
  int? _acceptedAt;
  Map<String, Object?>? _manifest;
  Timer? _timer;
  Future<void>? _flushing;
  String? _id;
  String? error;
  int _bufferBytes = 0;
  int _bytes = 0;
  int _sequence = 0;
  int _consistentRejectionStreak = 0;
  bool _writingAnomaly = false;
  final _locationAnomalies = <String>{};
  int _networkCandidateResets = 0;
  double? _lastConfirmedMeters;
  int? _lastNavigationAt;
  double? _lastVisualLatitude;
  double? _lastVisualLongitude;
  int? _lastVisualAt;
  bool _busy = false;
  bool get busy => _busy;
  bool get recording => _timer != null;
  int get size => _bytes;
  Duration get elapsed => _clock.elapsed;
  String? get navigation => _navigation?['state'] as String?;
  Map<String, bool> get providers => Map.unmodifiable(_providers);
  Map<String, Object?>? get latest => _latestAccepted ?? _latestRaw;
  num? get estimatedSpeed => _navigation?['speedKmh'] as num?;
  int? get measurementAgeMs {
    final age = latest?['ageMs'] as int?;
    final received = _acceptedAt;
    return age == null || received == null
        ? age
        : age + elapsed.inMilliseconds - received ~/ 1000;
  }

  double get acceptedHertz => _frequency(_acceptedTimes);
  Map<String, double> get rawHertz =>
      _rawTimes.map((source, times) => MapEntry(source, _frequency(times)));

  double _frequency(Queue<int> times) {
    final now = _clock.elapsedMicroseconds;
    final window = const Duration(seconds: 10).inMicroseconds;
    while (times.isNotEmpty && now - times.first > window) {
      times.removeFirst();
    }
    if (now == 0) return 0;
    return times.length * 1000000 / (now < window ? now : window);
  }

  Future<List<SavedTrip>> savedTrips() async {
    final ids = (await storage.trips())..sort((a, b) => b.compareTo(a));
    return Future.wait(
      ids
          .where((id) => id != _id)
          .map(
            (id) async => (
              id: id,
              bytes: await storage.eventSize(id),
              complete: await storage.read(id, 'end.json') != null,
            ),
          ),
    );
  }

  Future<void> start({
    required bool markerLights,
    required bool trafficLayer,
    bool? networkProviderAvailable,
    Map<String, Object?>? initialState,
  }) async {
    if (_busy || recording) return;
    _busy = true;
    error = null;
    notifyListeners();
    try {
      if ((await storage.trips()).length >= DiagnosticStorage.maxTrips) {
        error = 'storage_full';
        return;
      }
      final time = DateTime.now();
      final package = await PackageInfo.fromPlatform();
      final environment = await storage.environment();
      const buildCommit = String.fromEnvironment('GIT_COMMIT');
      final id = time.microsecondsSinceEpoch.toString();
      _manifest = {
        'version': 1,
        'schemaVersion': 2,
        'startedAt': time.toUtc().toIso8601String(),
        'clockAnchorMs': time.millisecondsSinceEpoch,
        'timeUnit': 'microseconds',
        'appVersion': package.version,
        'buildNumber': package.buildNumber,
        ...environment,
        'gitCommit': buildCommit.isNotEmpty
            ? buildCommit
            : environment['gitCommit'] ?? 'unknown',
        'configuration': {
          'markerLights': markerLights,
          'trafficLayer': trafficLayer,
          'diagnostics': true,
          'forceFusedLocation':
              PreferredLocationService.forceFusedLocationEnabled,
          'maximumFixAgeMs':
              LocationAccuracyPolicy.maximumFixAge.inMilliseconds,
          'networkPriorityMs':
              PreferredLocationService.networkPriorityWindow.inMilliseconds,
        },
      };
      await storage.put(id, 'manifest.json', jsonEncode(_manifest));
      _id = id;
      _sequence = 0;
      _bytes = 0;
      _dropped.clear();
      _sampleTimes.clear();
      _rawTimes.clear();
      _lastRawMeasurement.clear();
      _providers.clear();
      _acceptedTimes.clear();
      _latestRaw = null;
      _latestAccepted = null;
      _navigation = null;
      _acceptedAt = null;
      _consistentRejectionStreak = 0;
      _writingAnomaly = false;
      _locationAnomalies.clear();
      _networkCandidateResets = 0;
      _lastConfirmedMeters = null;
      _lastNavigationAt = null;
      _lastVisualLatitude = null;
      _lastVisualLongitude = null;
      _lastVisualAt = null;
      _clock
        ..reset()
        ..start();
      _timer = Timer.periodic(_flushInterval, (_) {
        unawaited(_flush());
        notifyListeners();
      });
      SchedulerBinding.instance.addTimingsCallback(_frames);
      NavigationTrace.sink = _record;
      if (initialState != null) {
        _record('location_state', initialState, false);
      }
      if (networkProviderAvailable != null) {
        _record('provider', {
          'source': 'android-network',
          'available': networkProviderAvailable,
        }, false);
      }
    } catch (_) {
      error = 'start_failed';
    } finally {
      _busy = false;
      notifyListeners();
    }
  }

  void _frames(List<FrameTiming> timings) {
    if (timings.isEmpty) return;
    var maxSpan = 0;
    var overBudget = 0;
    for (final timing in timings) {
      final span = timing.totalSpan.inMicroseconds;
      if (span > maxSpan) maxSpan = span;
      if (timing.buildDuration.inMicroseconds > 16667 ||
          timing.rasterDuration.inMicroseconds > 16667) {
        overBudget++;
      }
    }
    _record('frames', {
      'count': timings.length,
      'over16ms': overBudget,
      'maxSpanUs': maxSpan,
    }, false);
  }

  void _record(String event, Map<String, Object?> fields, bool sampled) {
    final allowed = _eventFields[event];
    if (!recording || allowed == null) return;
    final now = _clock.elapsedMicroseconds;
    final source = fields['source'];
    final reason = fields['reason'];
    if (event == 'location_decision' &&
        (reason == 'correlated_gnss_anomaly' ||
            reason == 'wall_clock_measurement_anomaly') &&
        _locationAnomalies.add(reason as String)) {
      _anomaly(reason, 'Android measurements disagree about their wall time', {
        'source': source,
        'wallOffsetMs': fields['wallOffsetMs'],
        'correlatedId': fields['correlatedId'],
      });
    } else if (event == 'location_recovery' &&
        reason == 'independent_network_confirmed') {
      _anomaly(
        'persistent_source_disagreement',
        'Repeated network observations contradict the previous reference',
        {
          'disagreementMeters': fields['disagreementMeters'],
          'confirmations': fields['candidateCount'],
        },
      );
    } else if (event == 'location_recovery' &&
        fields['reset'] == true &&
        reason != 'recovery_confirmed' &&
        ++_networkCandidateResets == 3) {
      _anomaly(
        'repeated_recovery_resets',
        'Network evidence has repeatedly reset',
        {'reason': reason, 'count': _networkCandidateResets},
      );
    }
    switch (event) {
      case 'raw_location' when source is String:
        _latestRaw = fields;
        _providers.putIfAbsent(source, () => true);
        if (fields['measurementMs'] case final int timestamp
            when timestamp > (_lastRawMeasurement[source] ?? 0)) {
          _lastRawMeasurement[source] = timestamp;
          (_rawTimes[source] ??= Queue<int>()).add(now);
        }
      case 'location_decision' when fields['accepted'] == true:
        _latestAccepted = _latestRaw;
        _acceptedAt = now;
        _acceptedTimes.add(now);
        _consistentRejectionStreak = 0;
      case 'location_decision' when fields['accepted'] != true:
        final reason = fields['reason'];
        if (reason == 'implausible_displacement' ||
            reason == 'network_conflict_unconfirmed') {
          _consistentRejectionStreak++;
          if (_consistentRejectionStreak == 3) {
            _anomaly(
              'repeated_location_rejection',
              'Three consecutive fresh measurements were rejected',
              {'reason': reason, 'count': _consistentRejectionStreak},
            );
          }
        } else {
          _consistentRejectionStreak = 0;
        }
      case 'provider' when source is String:
        _providers[source] = fields['available'] == true;
      case 'navigation':
        _navigation = fields;
        final speed = fields['speedKmh'];
        if (speed is num &&
            (speed > 180 || (fields['stationary'] == true && speed > 5)) &&
            _locationAnomalies.add('movement_speed_conflict')) {
          _anomaly(
            'movement_speed_conflict',
            'Speed or stationary state needs review',
            {
              'speedKmh': speed,
              'stationary': fields['stationary'],
              'source': _latestAccepted?['source'],
            },
          );
        }
        final confirmed = fields['confirmedMeters'];
        if (confirmed is num && _lastConfirmedMeters != null) {
          final elapsedMs = _lastNavigationAt == null
              ? 1000
              : now - _lastNavigationAt!;
          final allowed =
              45 +
              ((fields['speedKmh'] as num?)?.toDouble() ?? 0) /
                  3.6 *
                  (elapsedMs / 1000) *
                  3;
          if ((confirmed.toDouble() - _lastConfirmedMeters!).abs() > allowed) {
            _anomaly(
              'implausible_route_progress',
              'Confirmed route progress changed faster than movement allows',
              {
                'previousMeters': _lastConfirmedMeters,
                'currentMeters': confirmed,
                'elapsedMs': elapsedMs,
              },
            );
          }
        }
        _lastConfirmedMeters = confirmed is num ? confirmed.toDouble() : null;
        _lastNavigationAt = now;
        if (fields['offsetMeters'] is num &&
            fields['snapped'] == true &&
            (fields['offsetMeters'] as num) > 20) {
          _anomaly(
            'snapping_threshold_violation',
            'Marker remained snapped beyond the configured hysteresis',
            {'offsetMeters': fields['offsetMeters']},
          );
        }
      case 'route'
          when fields['operation'] == 'reroute' &&
              fields['status'] == 'requested' &&
              fields['offsetMeters'] is num &&
              (fields['offsetMeters'] as num) > 60:
        _anomaly(
          'delayed_reroute_trigger',
          'Reroute was requested after a large accumulated deviation',
          {'offsetMeters': fields['offsetMeters']},
        );
      case 'visual':
        if (fields['skippedSamples'] case final int count when count > 0) {
          _dropped.update(
            'visual',
            (previous) => previous + count,
            ifAbsent: () => count,
          );
        }
        final latitude = fields['latitude'];
        final longitude = fields['longitude'];
        if (latitude is num &&
            longitude is num &&
            _lastVisualLatitude != null &&
            _lastVisualLongitude != null) {
          final elapsedMs = _lastVisualAt == null ? 1000 : now - _lastVisualAt!;
          final moved = _approxDistance(
            _lastVisualLatitude!,
            _lastVisualLongitude!,
            latitude.toDouble(),
            longitude.toDouble(),
          );
          if (elapsedMs <= 1000 && moved > 35) {
            _anomaly(
              'visual_position_jump',
              'Visual position moved farther than a normal fix supports',
              {'distanceMeters': moved, 'elapsedMs': elapsedMs},
            );
          }
        }
        _lastVisualLatitude = latitude is num ? latitude.toDouble() : null;
        _lastVisualLongitude = longitude is num ? longitude.toDouble() : null;
        _lastVisualAt = now;
    }
    final sampleKey = '$event/${source ?? ''}';
    if (sampled && now - (_sampleTimes[sampleKey] ?? -250000) < 250000) {
      _countDrop(event);
      return;
    }
    if (sampled) _sampleTimes[sampleKey] = now;
    final line = jsonEncode({
      'tUs': now,
      'seq': _sequence++,
      'event': event,
      for (final key in allowed)
        if (fields.containsKey(key)) key: _finite(fields[key]),
    });
    final bytes = utf8.encode(line).length + 1;
    if (event == 'route' && _bufferBytes + bytes > _bufferLimit) {
      _countDrop(event);
      return;
    }
    if (_bytes + bytes > DiagnosticStorage.sessionLimit ||
        _bufferBytes + bytes > _bufferLimit) {
      _countDrop(event);
      error = 'recording_limit';
      unawaited(stop(reason: 'recording_limit'));
      return;
    }
    _buffer.writeln(line);
    _bytes += bytes;
    _bufferBytes += bytes;
    if (_bufferBytes > 64 * 1024) unawaited(_flush());
  }

  void _anomaly(String kind, String reason, Map<String, Object?> supporting) {
    if (_writingAnomaly || !recording) return;
    _writingAnomaly = true;
    try {
      _record('anomaly', {
        'kind': kind,
        'severity': 'warning',
        'reason': reason,
        'supporting': supporting,
      }, false);
    } finally {
      _writingAnomaly = false;
    }
  }

  double _approxDistance(double aLat, double aLon, double bLat, double bLon) {
    final latitude = (aLat + bLat) * 0.5 * 0.017453292519943295;
    final north = (bLat - aLat) * 111195;
    final east = (bLon - aLon) * 111195 * math.cos(latitude);
    return math.sqrt(north * north + east * east);
  }

  void recordInteraction(
    String id, {
    String? operationId,
    String? screen,
    String? action,
    Object? value,
    String? result,
  }) {
    _record('interaction', {
      'id': id,
      'operationId': operationId,
      'screen': screen,
      'action': action,
      'value': value,
      'result': result,
    }, false);
  }

  void recordMessage({
    required String id,
    required String phase,
    required String text,
    String type = 'banner',
    String severity = 'info',
    String? trigger,
    String? errorCategory,
    String? operationId,
    bool automatic = false,
    List<String> actions = const [],
    String? selectedAction,
  }) {
    _record('user_message', {
      'id': id,
      'phase': phase,
      'text': text,
      'type': type,
      'severity': severity,
      'trigger': trigger,
      'errorCategory': errorCategory,
      'operationId': operationId,
      'automatic': automatic,
      'actions': actions,
      'selectedAction': selectedAction,
    }, false);
  }

  void bookmark({String? note}) {
    if (!recording) return;
    final position = _latestAccepted ?? _latestRaw;
    _record('diagnostic_bookmark', {
      'note': note,
      'latitude': position?['latitude'],
      'longitude': position?['longitude'],
      'source': position?['source'],
      'navigationState': _navigation?['state'],
      'maneuver': _navigation?['maneuver'],
      'maneuverMeters': _navigation?['maneuverMeters'],
      'routeMeters': _navigation?['confirmedMeters'],
    }, false);
  }

  void _countDrop(String event) =>
      _dropped.update(event, (count) => count + 1, ifAbsent: () => 1);

  Future<void> _flush() {
    if (_buffer.isEmpty || _flushing != null) {
      return _flushing ?? Future<void>.value();
    }
    final batch = _buffer.toString();
    _buffer.clear();
    _bufferBytes = 0;
    return _flushing = storage
        .append(_id!, batch)
        .then<void>(
          (_) {},
          onError: (Object _) {
            error = 'storage_write_failed';
            if (recording) {
              scheduleMicrotask(() => unawaited(stop(reason: error!)));
            }
          },
        )
        .whenComplete(() => _flushing = null);
  }

  Future<void> stop({String reason = 'user'}) async {
    if (!recording) return;
    _busy = true;
    _timer?.cancel();
    _timer = null;
    NavigationTrace.sink = null;
    SchedulerBinding.instance.removeTimingsCallback(_frames);
    _clock.stop();
    try {
      await _flushing;
      if (error != 'storage_write_failed') await _flush();
      if (error != 'storage_write_failed') {
        await storage.put(
          _id!,
          'end.json',
          jsonEncode({
            'durationUs': _clock.elapsedMicroseconds,
            'bytes': _bytes,
            'stopReason': reason,
            'droppedEvents': _dropped,
          }),
        );
      }
    } catch (_) {
      error = 'storage_write_failed';
    } finally {
      _buffer.clear();
      _bufferBytes = 0;
      _id = null;
      _busy = false;
      notifyListeners();
    }
  }

  Future<void> delete(String id) => storage.remove(id);

  Future<Uint8List> archive(String id) async {
    final rawManifest = await storage.read(id, 'manifest.json');
    final rawEvents = await storage.read(id, 'events.jsonl') ?? '';
    final rawEnd = await storage.read(id, 'end.json');
    final manifest = {
      if (rawManifest != null)
        ...jsonDecode(rawManifest) as Map<String, dynamic>,
      if (rawEnd != null) ...jsonDecode(rawEnd) as Map<String, dynamic>,
      'recovered': rawEnd == null,
    };
    // Entries are newline-terminated. Discard a partial final write after a crash.
    final events = rawEvents.substring(0, rawEvents.lastIndexOf('\n') + 1);
    return compute(_zip, (jsonEncode(manifest), events));
  }
}

Object? _finite(Object? value) => switch (value) {
  double value when !value.isFinite => null,
  Map<Object?, Object?> map => {
    for (final entry in map.entries)
      if (entry.key is String) entry.key as String: _finite(entry.value),
  },
  List<Object?> items => items.map(_finite).toList(growable: false),
  num() || String() || bool() => value,
  _ => null,
};

Uint8List _zip((String, String) data) => ZipEncoder().encodeBytes(
  Archive()
    ..addFile(ArchiveFile.string('manifest.json', data.$1))
    ..addFile(ArchiveFile.string('events.jsonl', data.$2)),
);

// Each producer supplies normalized fields. URLs, errors, request and response
// bodies, headers, account fields and Wi-Fi identifiers are never serialized.
const _eventFields = <String, Set<String>>{
  'turnSignal': {
    'maneuver',
    'direction',
    'routePosition',
    'remainingMeters',
    'reliableSpeedMps',
    'estimatedSeconds',
    'intermediateSameSideTurnsMeters',
    'activationReason',
    'active',
    'routeRevision',
    'guidanceManeuver',
  },
  'turnSignalLighting': {'signalKey', 'side', 'phase', 'red', 'amber'},
  'raw_location': {
    'source',
    'measurementMs',
    'receivedMs',
    'ageMs',
    'latitude',
    'longitude',
    'accuracy',
    'speed',
    'speedValid',
    'speedAccuracy',
    'heading',
    'headingAccuracy',
    'altitude',
    'altitudeAccuracy',
    'mocked',
    'elapsedRealtimeNs',
    'receivedElapsedRealtimeNs',
    'monotonicAgeMs',
    'wallOffsetMs',
    'cached',
  },
  'location_decision': {
    'source',
    'measurementMs',
    'accepted',
    'reason',
    'reliability',
    'ageMs',
    'accuracy',
    'freshnessLimitMs',
    'comparisonWindowMs',
    'wallOffsetMs',
    'correlatedId',
  },
  'location_state': {
    'location',
    'navigation',
    'camera',
    'presentation',
    'warnings',
    'panels',
    'configuration',
  },
  'location_recovery': {
    'source',
    'candidateCount',
    'requiredCount',
    'hasIndependentNetwork',
    'durationMs',
    'disagreementMeters',
    'reset',
    'reason',
  },
  'location_settings': {
    'enabled',
    'precise',
    'wifiEnabled',
    'wifiConnected',
    'gpsEnabled',
    'networkEnabled',
  },
  'location_permission': {'permission'},
  'provider': {'source', 'available'},
  'navigation': {
    'state',
    'latitude',
    'longitude',
    'speedKmh',
    'acceleration',
    'heading',
    'fixId',
    'confirmedMeters',
    'stationary',
    'forecastMs',
    'forecastTarget',
    'laneStatus',
    'speedLimitStatus',
    'remainingMeters',
    'offsetMeters',
    'snapped',
    'offRoute',
    'arrival',
    'forecastMps',
    'maneuver',
    'maneuverMeters',
    'lanes',
    'speedLimit',
    'brakes',
    'headlights',
    'signal',
  },
  'route': {
    'streetNames',
    'reason',
    'destination',
    'requestedOrigin',
    'zoneId',
    'firstUTurnIndex',
    'firstUTurnRight',
    'geometry',
    'traffic',
    'maneuvers',
    'duration',
    'distance',
    'status',
    'operation',
    'failure',
    'alternatives',
    'lanes',
    'toll',
    'latitude',
    'longitude',
  },
  'route_match': {
    'reason',
    'previousSegment',
    'previousMeters',
    'selectedSegment',
    'reachableMeters',
    'candidates',
  },
  'visual': {
    'latitude',
    'longitude',
    'heading',
    'visualMeters',
    'trimMeters',
    'zoom',
    'tilt',
    'following',
    'cameraLatitude',
    'cameraLongitude',
    'cameraBearing',
    'roll',
    'elevation',
    'signal',
    'brakes',
    'headlights',
    'durationMs',
    'speedMps',
    'skippedSamples',
  },
  'frames': {'count', 'over16ms', 'maxSpanUs'},
  'interaction': {'id', 'operationId', 'screen', 'action', 'value', 'result'},
  'user_message': {
    'id',
    'phase',
    'text',
    'type',
    'severity',
    'trigger',
    'errorCategory',
    'operationId',
    'automatic',
    'actions',
    'selectedAction',
  },
  'diagnostic_bookmark': {
    'note',
    'latitude',
    'longitude',
    'source',
    'navigationState',
    'maneuver',
    'maneuverMeters',
    'routeMeters',
  },
  'anomaly': {'kind', 'severity', 'reason', 'supporting', 'operationId'},
  'camera_presentation': {
    'phase',
    'reason',
    'currentLatitude',
    'currentLongitude',
    'currentBearing',
    'currentZoom',
    'currentTilt',
    'targetLatitude',
    'targetLongitude',
    'targetBearing',
    'targetZoom',
    'targetTilt',
    'viewport',
    'safeArea',
    'navigationAnchor',
    'maneuverIndex',
    'maneuverMeters',
  },
  'screen_layout': {
    'screenSize',
    'devicePixelRatio',
    'safeArea',
    'usableViewport',
    'markerScreen',
    'groundAnchorScreen',
    'maneuverScreen',
    'markerObscured',
    'maneuverObscured',
    'visiblePanel',
    'loading',
    'maneuver',
  },
  'maneuver_projection': {'segment', 'x', 'y', 'insideUsableViewport'},
};
