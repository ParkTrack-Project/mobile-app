import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:mobile/core/network/api_exception.dart';
import 'package:mobile/core/services/navigation_trace.dart';
import 'package:mobile/core/services/preferred_location_service.dart';
import 'package:mobile/core/services/yandex_web_route.dart';
import 'package:mobile/core/utils/nav_math.dart';
import 'package:mobile/core/utils/navigation_lanes.dart';
import 'package:mobile/presentation/providers/app_providers.dart';
import 'package:mobile/presentation/providers/navigation_provider.dart';
import 'package:yandex_mapkit/yandex_mapkit.dart';

void main() {
  final path = Platform.environment['PARKTRACK_REPLAY'];
  testWidgets('replay the recorded production navigation inputs', (
    tester,
  ) async {
    final archive = path == null
        ? null
        : ZipDecoder().decodeBytes(File(path).readAsBytesSync());
    final manifest = archive == null
        ? {'version': 1, 'platform': 'android'}
        : jsonDecode(utf8.decode(archive.findFile('manifest.json')!.content))
              as Map<String, dynamic>;
    final events = archive == null
        ? File(
            'test/fixtures/navigation_fallback_reroute.jsonl',
          ).readAsStringSync()
        : utf8.decode(archive.findFile('events.jsonl')!.content);
    expect(manifest['version'], 1);
    final start = _option('PARKTRACK_REPLAY_START', 0) * 1000000;
    final end = _option('PARKTRACK_REPLAY_END', double.infinity) * 1000000;
    final rate = _option('PARKTRACK_REPLAY_RATE', 0);
    final outputs = <Map<String, Object?>>[];
    var timeUs = 0;
    var wallUs = 0;
    var fixes = 0;
    int? measurementOrigin;
    final epoch = DateTime.utc(2025);
    DateTime clock() => epoch.add(Duration(microseconds: timeUs));
    final input = StreamController<LocationInput>();
    final service = PreferredLocationService(
      preferAndroidNetwork: manifest['platform'] == 'android',
      locationInput: input.stream,
      clock: clock,
    );
    Completer<YandexRoute?>? pendingReroute;
    void returnReroute(YandexRoute? route, {AppFailure? failure}) {
      final request = pendingReroute;
      pendingReroute = null;
      if (request == null) return;
      if (failure == null) {
        request.complete(route);
      } else {
        request.completeError(failure);
      }
    }

    final container = ProviderContainer(
      overrides: [
        preferredLocationServiceProvider.overrideWithValue(service),
        navigationClockProvider.overrideWithValue(clock),
        navigationRerouteRequestProvider.overrideWithValue(
          (_, _) => (pendingReroute = Completer<YandexRoute?>()).future,
        ),
      ],
    );
    final accepted = service.watchCurrentPosition().listen((_) {});
    await tester.pump();
    NavigationTrace.sink = (event, fields, _) {
      if (timeUs >= start &&
          (event == 'location_decision' ||
              event == 'navigation' ||
              event == 'provider' ||
              event == 'route')) {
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
      for (final line in const LineSplitter().convert(events)) {
        final row = jsonDecode(line) as Map<String, dynamic>;
        final event = row['event'];
        if (event != 'raw_location' &&
            event != 'route' &&
            event != 'provider' &&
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
          fixes++;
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
          input.add((position: position, source: source, available: null));
          await tester.pump();
        } else if (event == 'provider') {
          final source = row['source'];
          final available = row['available'];
          if (source is String && available is bool) {
            input.add((position: null, source: source, available: available));
            await tester.pump();
          }
        } else if (event == 'route' && row['operation'] == 'reroute') {
          final status = row['status'];
          if (status == 'failed' || status == 'ignored') {
            final kind = AppFailureKind.values.asNameMap()[row['failure']];
            returnReroute(
              null,
              failure: kind == null ? null : AppFailure(kind),
            );
            await tester.pump();
          }
        } else if (event == 'route' &&
            row['operation'] == 'guidance' &&
            row['status'] == 'installed') {
          final route = _recordedRoute(row);
          if (route.points.length < 2) continue;
          if (row['reason'] == 'reroute') {
            returnReroute(route);
            await tester.pump();
            continue;
          }
          final initial = service.recentAcceptedPosition;
          if (row['reason'] == 'selection') {
            if (initial != null) notifier.replaceGuidedRoute(route, initial);
            await tester.pump();
            continue;
          }
          final destination = _point(row['destination']) ?? route.points.last;
          await notifier.startNavigation(
            zoneId: row['zoneId'] as int? ?? 0,
            route: route.points,
            traffic: route.traffic,
            firstUTurnIndex: route.firstUTurnIndex,
            firstUTurnRight: route.firstUTurnRight,
            requestedOrigin: route.requestedOrigin,
            maneuverPositions: route.maneuverPositions,
            outgoingStreetNames: route.outgoingStreetNames,
            routeLaneSigns: route.routeLaneSigns,
            totalSeconds: route.durationSeconds,
            totalMeters: route.distanceMeters,
            initialPosition: initial == null
                ? route.points.first
                : Point(
                    latitude: initial.latitude,
                    longitude: initial.longitude,
                  ),
            initialFixAt: initial?.timestamp,
            initialAccuracy: initial?.accuracy ?? 0,
            destLat: destination.latitude,
            destLon: destination.longitude,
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
      expect(fixes, greaterThan(0));
      if (archive == null) {
        expect(
          outputs,
          contains(
            predicate<Map<String, Object?>>(
              (row) =>
                  row['tUs'] == 680000 &&
                  row['source'] == 'android-fused' &&
                  row['accepted'] == true,
            ),
          ),
        );
        expect(
          outputs,
          contains(
            predicate<Map<String, Object?>>(
              (row) =>
                  row['tUs'] == 2300000 &&
                  row['operation'] == 'reroute' &&
                  row['failure'] == 'timeout',
            ),
          ),
        );
        expect(
          outputs,
          contains(
            predicate<Map<String, Object?>>(
              (row) =>
                  row['tUs'] == 9100000 &&
                  row['status'] == 'installed' &&
                  row['reason'] == 'reroute',
            ),
          ),
        );
      }
    } finally {
      NavigationTrace.sink = null;
      returnReroute(null);
      await tester.pump();
      container.dispose();
      unawaited(accepted.cancel());
      unawaited(input.close());
      await tester.pump();
    }
  });
}

YandexRoute _recordedRoute(Map<String, dynamic> row) => YandexRoute(
  points: (row['geometry'] as List).map(_point).whereType<Point>().toList(),
  durationSeconds: _number(row, 'duration', 0),
  distanceMeters: _number(row, 'distance', 0),
  traffic: (row['traffic'] as List? ?? const [])
      .map((name) => RouteTraffic.values.byName(name as String))
      .toList(),
  maneuverPositions: (row['maneuvers'] as List? ?? const [])
      .map((number) => (number as num).toDouble())
      .toList(),
  firstUTurnIndex: row['firstUTurnIndex'] as int?,
  firstUTurnRight: row['firstUTurnRight'] as bool?,
  requestedOrigin: _point(row['requestedOrigin']),
  outgoingStreetNames: {
    for (final item in row['streetNames'] as List? ?? const [])
      if (item case [final num index, final String name])
        index.toDouble(): name,
  },
  routeLaneSigns: [
    for (final item in row['lanes'] as List? ?? const [])
      if (item case [final num position, final num maneuver, final List lanes])
        (
          position: position.toDouble(),
          maneuverPosition: maneuver.toDouble(),
          lanes: [
            for (final lane in lanes)
              if (lane case [final List directions, final String use])
                (
                  directions: directions
                      .map(
                        (direction) =>
                            LaneDirection.values.byName(direction as String),
                      )
                      .toList(),
                  use: LaneUse.values.byName(use),
                ),
          ],
        ),
  ],
);

Point? _point(Object? value) => switch (value) {
  [final num lat, final num lon] => Point(
    latitude: lat.toDouble(),
    longitude: lon.toDouble(),
  ),
  _ => null,
};

double _number(Map<String, dynamic> row, String name, [double? fallback]) =>
    (row[name] as num?)?.toDouble() ?? fallback ?? double.nan;

double _option(String name, double fallback) =>
    double.tryParse(Platform.environment[name] ?? '') ?? fallback;
