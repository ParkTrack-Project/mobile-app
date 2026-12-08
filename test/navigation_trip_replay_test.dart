import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:mobile/core/services/navigation_trace.dart';
import 'package:mobile/core/services/preferred_location_service.dart';
import 'package:mobile/core/utils/nav_math.dart';
import 'package:mobile/presentation/providers/app_providers.dart';
import 'package:mobile/presentation/providers/navigation_provider.dart';
import 'package:yandex_mapkit/yandex_mapkit.dart';

void main() {
  final path = Platform.environment['PARKTRACK_REPLAY'];
  testWidgets('replay the recorded production navigation inputs', (
    tester,
  ) async {
    final archive = ZipDecoder().decodeBytes(File(path!).readAsBytesSync());
    String read(String name) => utf8.decode(archive.findFile(name)!.content);
    final manifest = jsonDecode(read('manifest.json')) as Map<String, dynamic>;
    expect(manifest['version'], 1);
    final start = _option('PARKTRACK_REPLAY_START', 0) * 1000000;
    final end = _option('PARKTRACK_REPLAY_END', double.infinity) * 1000000;
    final rate = _option('PARKTRACK_REPLAY_RATE', 0);
    final outputs = <Map<String, Object?>>[];
    var timeUs = 0;
    var wallUs = 0;
    final measurementOrigin = manifest['clockAnchorMs'] as int?;
    final rows = [
      for (final line in const LineSplitter().convert(read('events.jsonl')))
        jsonDecode(line) as Map<String, dynamic>,
    ];
    final epoch = DateTime.utc(2025);
    DateTime clock() => epoch.add(Duration(microseconds: timeUs));
    final input = StreamController<LocationInput>();
    final initialState = rows
        .where((row) => row['event'] == 'location_state')
        .firstOrNull;
    final initialLocation = initialState?['location'];
    final initialAccepted = initialLocation is Map
        ? _snapshotPosition(
            initialLocation['accepted'],
            epoch,
            measurementOrigin,
          )
        : null;
    final initialAcceptedSource = initialLocation is Map
        ? _snapshotSource(initialLocation['accepted'])
        : null;
    final service = PreferredLocationService(
      preferAndroidNetwork: manifest['platform'] == 'android',
      locationInput: input.stream,
      clock: clock,
      initialAcceptedPosition: initialAccepted,
      initialAcceptedSource: initialAcceptedSource,
      initialNetworkPosition: initialLocation is Map
          ? _snapshotPosition(
              initialLocation['network'],
              epoch,
              measurementOrigin,
            )
          : null,
    );
    // Older Android archives stored the measurement boot time only. Estimate
    // the boot-to-replay offset from ordinary wall-age observations.
    final bootOrigins = [
      for (final row in rows)
        if (row['event'] == 'raw_location' &&
            row['elapsedRealtimeNs'] is int &&
            row['ageMs'] is int &&
            (row['ageMs'] as int).abs() <= 3000)
          (row['elapsedRealtimeNs'] as int) +
              (row['ageMs'] as int) * 1000000 -
              (row['tUs'] as int) * 1000,
    ]..sort();
    final bootOrigin = bootOrigins.isEmpty
        ? null
        : bootOrigins[bootOrigins.length ~/ 2];
    final container = ProviderContainer(
      overrides: [
        preferredLocationServiceProvider.overrideWithValue(service),
        navigationClockProvider.overrideWithValue(clock),
        navigationRerouteRequestProvider.overrideWithValue(
          (_, _) async => null,
        ),
      ],
    );
    final accepted = service.watchCurrentPosition().listen((_) {});
    await tester.pump();
    NavigationTrace.sink = (event, fields, _) {
      if (timeUs >= start &&
          (event == 'location_decision' ||
              event == 'location_recovery' ||
              event == 'navigation' ||
              event == 'provider' ||
              event == 'route' ||
              event == 'route_match')) {
        outputs.add({
          'tUs': timeUs,
          'event': event,
          ...fields,
          if (fields['measurementMs'] case final int ms)
            'measurementMs': ms - epoch.millisecondsSinceEpoch,
          if (fields['fixId'] case final int us)
            'fixId': us - epoch.microsecondsSinceEpoch,
        });
      }
    };
    try {
      final notifier = container.read(navigationProvider.notifier);
      for (final row in rows) {
        final event = row['event'];
        if (event != 'raw_location' &&
            event != 'route' &&
            event != 'navigation') {
          continue;
        }
        final eventUs = row['tUs'] as int;
        if (eventUs > end) break;
        final elapsed = Duration(microseconds: eventUs - timeUs);
        timeUs = eventUs;
        if (rate > 0 && eventUs >= start) {
          final delay = Duration(
            microseconds: ((eventUs - wallUs) / rate).round(),
          );
          await tester.runAsync(() => Future<void>.delayed(delay));
        }
        wallUs = eventUs;
        await tester.pump(elapsed);
        if (event == 'raw_location') {
          final ageMs = row['ageMs'] as int;
          final fix = Position(
            latitude: _number(row, 'latitude'),
            longitude: _number(row, 'longitude'),
            timestamp: clock().subtract(Duration(milliseconds: ageMs)),
            accuracy: _number(row, 'accuracy'),
            altitude: _number(row, 'altitude', 0),
            altitudeAccuracy: _number(row, 'altitudeAccuracy', 0),
            heading: _number(row, 'heading', -1),
            headingAccuracy: _number(row, 'headingAccuracy', 0),
            speed: _number(row, 'speed', -1),
            speedAccuracy: _number(row, 'speedAccuracy', 0),
            isMocked: row['mocked'] == true,
          );
          final source = row['source'] as String;
          final position = source.startsWith('android-')
              ? AndroidProviderPosition({
                  ...fix.toJson(),
                  'provider': source.substring('android-'.length),
                  'elapsed_realtime_ns': row['elapsedRealtimeNs'],
                  'received_elapsed_realtime_ns':
                      row['receivedElapsedRealtimeNs'] ??
                      (bootOrigin == null ? null : bootOrigin + eventUs * 1000),
                  'received_wall_time_ms': clock().millisecondsSinceEpoch,
                  'cached': row['cached'],
                })
              : fix;
          input.add((position: position, source: source, available: null));
          await tester.pump();
        } else if (event == 'route' &&
            row['operation'] == 'guidance' &&
            row['status'] == 'installed') {
          final points = (row['geometry'] as List).map((value) {
            final pair = value as List;
            return Point(
              latitude: (pair[0] as num).toDouble(),
              longitude: (pair[1] as num).toDouble(),
            );
          }).toList();
          if (points.length < 2) continue;
          final initial = service.recentAcceptedPosition;
          await notifier.startNavigation(
            zoneId: 0,
            route: points,
            traffic: (row['traffic'] as List? ?? const [])
                .map((name) => RouteTraffic.values.byName(name as String))
                .toList(),
            maneuverPositions: (row['maneuvers'] as List? ?? const [])
                .map((number) => (number as num).toDouble())
                .toList(),
            totalSeconds: _number(row, 'duration', 0),
            totalMeters: _number(row, 'distance', 0),
            initialPosition: initial == null
                ? points.first
                : Point(
                    latitude: initial.latitude,
                    longitude: initial.longitude,
                  ),
            initialFixAt: initial?.timestamp,
            initialAccuracy: initial?.accuracy ?? 0,
            destLat: points.last.latitude,
            destLon: points.last.longitude,
          );
        } else if (event == 'navigation' &&
            row['state'] == 'stopped' &&
            container.read(navigationProvider) != null) {
          notifier.stop();
        }
      }
      final output = Platform.environment['PARKTRACK_REPLAY_OUTPUT'];
      if (output != null) {
        File(
          output,
        ).writeAsStringSync('${outputs.map(jsonEncode).join('\n')}\n');
      }
      if (Platform.environment['PARKTRACK_VERIFY_LOCATION_RECOVERY'] == '1') {
        final decisions = outputs.where(
          (row) => row['event'] == 'location_decision',
        );
        final accepted = decisions.where((row) => row['accepted'] == true);
        expect(accepted, isNotEmpty);
        expect(
          accepted.every((row) => row['source'] == 'android-network'),
          isTrue,
        );
        final recovery = accepted.singleWhere(
          (row) => row['reason'] == 'recovered_from_previous_reference',
        );
        expect(recovery['tUs'], lessThan(15000000));
        expect(
          outputs
              .where((row) => row['event'] == 'navigation')
              .every((row) => (row['speedKmh'] as num? ?? 0) <= 5),
          isTrue,
        );
      }
      expect(
        outputs.where((row) => row['event'] == 'location_decision'),
        isNotEmpty,
      );
    } finally {
      NavigationTrace.sink = null;
      container.dispose();
      unawaited(accepted.cancel());
      unawaited(input.close());
      await tester.pump();
    }
  }, skip: path == null);
}

Position? _snapshotPosition(Object? value, DateTime epoch, int? origin) {
  if (value is! Map) return null;
  final latitude = value['latitude'];
  final longitude = value['longitude'];
  final timestamp = value['timestampMs'];
  if (latitude is! num ||
      longitude is! num ||
      timestamp is! num ||
      origin == null) {
    return null;
  }
  return Position(
    latitude: latitude.toDouble(),
    longitude: longitude.toDouble(),
    timestamp: epoch.add(Duration(milliseconds: timestamp.toInt() - origin)),
    accuracy: (value['accuracy'] as num?)?.toDouble() ?? 0,
    altitude: 0,
    altitudeAccuracy: 0,
    heading: (value['heading'] as num?)?.toDouble() ?? 0,
    headingAccuracy: 0,
    speed: (value['speed'] as num?)?.toDouble() ?? 0,
    speedAccuracy: 0,
    isMocked: false,
  );
}

String? _snapshotSource(Object? value) =>
    value is Map && value['source'] is String
    ? value['source'] as String
    : null;

double _number(Map<String, dynamic> row, String name, [double? fallback]) =>
    (row[name] as num?)?.toDouble() ?? fallback ?? double.nan;

double _option(String name, double fallback) =>
    double.tryParse(Platform.environment[name] ?? '') ?? fallback;
