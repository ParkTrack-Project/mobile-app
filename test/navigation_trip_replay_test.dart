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
    int? measurementOrigin;
    final epoch = DateTime.utc(2025);
    DateTime clock() => epoch.add(Duration(microseconds: timeUs));
    final input = StreamController<LocationInput>();
    final service = PreferredLocationService(
      preferAndroidNetwork: manifest['platform'] == 'android',
      locationInput: input.stream,
      clock: clock,
    );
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
          (event == 'location_decision' || event == 'navigation')) {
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
      for (final line in const LineSplitter().convert(read('events.jsonl'))) {
        final row = jsonDecode(line) as Map<String, dynamic>;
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
          final received = row['receivedMs'] as int;
          final measured = row['measurementMs'] as int;
          measurementOrigin ??= received - eventUs ~/ 1000;
          final fix = Position(
            latitude: _number(row, 'latitude'),
            longitude: _number(row, 'longitude'),
            timestamp: epoch.add(
              Duration(milliseconds: measured - measurementOrigin),
            ),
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
                })
              : fix;
          input.add((
            position: position,
            network: source == 'android-network',
            gps: source == 'android-gps',
          ));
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

double _number(Map<String, dynamic> row, String name, [double? fallback]) =>
    (row[name] as num?)?.toDouble() ?? fallback ?? double.nan;

double _option(String name, double fallback) =>
    double.tryParse(Platform.environment[name] ?? '') ?? fallback;
