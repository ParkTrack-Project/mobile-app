import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter/animation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:mobile/core/network/api_exception.dart';
import 'package:mobile/core/services/navigation_trace.dart';
import 'package:mobile/core/services/preferred_location_service.dart';
import 'package:mobile/core/services/yandex_web_route.dart';
import 'package:mobile/core/utils/nav_math.dart';
import 'package:mobile/core/utils/navigation_lanes.dart';
import 'package:mobile/core/utils/navigation_visual_motion.dart';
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
    final rows = [
      for (final line in const LineSplitter().convert(events))
        jsonDecode(line) as Map<String, dynamic>,
    ];
    final checkpoints =
        Platform.environment['PARKTRACK_REPLAY_ROUTE_MODE'] == 'checkpoints';
    final responses =
        <({Map<String, dynamic> request, Map<String, dynamic> response})>[];
    Map<String, dynamic>? recordedRequest;
    for (final row in rows) {
      if (row['operation'] == 'reroute' && row['status'] == 'requested') {
        recordedRequest = row;
      } else if (row['operation'] == 'guidance' &&
          row['status'] == 'installed' &&
          row['reason'] == 'reroute' &&
          recordedRequest != null) {
        responses.add((request: recordedRequest, response: row));
        recordedRequest = null;
      }
    }
    final pairResponses = !checkpoints && responses.isNotEmpty;
    expect(manifest['version'], 1);
    final start = _option('PARKTRACK_REPLAY_START', 0) * 1000000;
    final end = _option('PARKTRACK_REPLAY_END', double.infinity) * 1000000;
    final rate = _option('PARKTRACK_REPLAY_RATE', 0);
    final outputs = <Map<String, Object?>>[];
    var timeUs = 0;
    var wallUs = 0;
    var fixes = 0;
    int? measurementOrigin = manifest['clockAnchorMs'] as int?;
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
        navigationRerouteRequestProvider.overrideWithValue((from, _) async {
          if (!pairResponses) {
            return (pendingReroute = Completer<YandexRoute?>()).future;
          }
          int? best;
          var bestScore = double.infinity;
          for (final (index, item) in responses.indexed) {
            final request = item.request;
            final seconds = (timeUs - (request['tUs'] as int)).abs() / 1000000;
            if (seconds > 45) continue;
            final distance = navDistanceM(
              from,
              Point(
                latitude: _number(request, 'latitude'),
                longitude: _number(request, 'longitude'),
              ),
            );
            if (distance > 65 || distance + seconds >= bestScore) continue;
            best = index;
            bestScore = distance + seconds;
          }
          if (best == null) {
            outputs.add({
              'tUs': timeUs,
              'event': 'replay_route_outcome',
              'status': 'no_recorded_response',
            });
            return null;
          }
          final item = responses.removeAt(best);
          outputs.add({
            'tUs': timeUs,
            'event': 'replay_route_outcome',
            'status': 'recorded_response',
            'recordedRequestUs': item.request['tUs'],
          });
          await Future<void>.delayed(
            Duration(
              microseconds:
                  (item.response['tUs'] as int) - (item.request['tUs'] as int),
            ),
          );
          return _recordedRoute(item.response);
        }),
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
    final animation = AnimationController(vsync: const TestVSync());
    NavigationPose? displayed;
    NavigationPoseMotion? motion;
    animation.addListener(() => displayed = motion?.sample(animation.value));
    final poseSubscription = container.listen(navigationProvider, (prev, nav) {
      if (nav == null) {
        animation.stop();
        motion = null;
        displayed = null;
      } else if (prev?.fixId != nav.fixId ||
          prev?.isRecalculating != nav.isRecalculating ||
          prev?.currentPosition != nav.currentPosition ||
          !identical(prev?.route, nav.route)) {
        final next = nav.poseMotionFrom(prev, displayed, suspended: false);
        animation.stop();
        motion = next;
        if (next.duration == Duration.zero) {
          displayed = next.sample(1);
        } else {
          animation.duration = next.duration;
          animation.forward(from: 0);
        }
      }
    });
    try {
      final notifier = container.read(navigationProvider.notifier);
      for (final row in rows) {
        final event = row['event'];
        if (event != 'raw_location' &&
            event != 'route' &&
            event != 'provider' &&
            event != 'navigation' &&
            event != 'visual') {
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
                  'received_elapsed_realtime_ns':
                      row['receivedElapsedRealtimeNs'] ??
                      (bootOrigin == null ? null : bootOrigin + eventUs * 1000),
                  'received_wall_time_ms': clock().millisecondsSinceEpoch,
                  'cached': row['cached'],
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
          if (!pairResponses && (status == 'failed' || status == 'ignored')) {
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
            if (pairResponses) continue;
            if (!checkpoints || pendingReroute != null) {
              returnReroute(route);
              await tester.pump();
              continue;
            }
          }
          final initial = service.recentAcceptedPosition;
          final destination = _point(row['destination']) ?? route.points.last;
          final parkingReplacement = row['reason'] == 'parking_replacement';
          if (row['reason'] == 'selection' ||
              parkingReplacement ||
              (checkpoints && row['reason'] == 'reroute')) {
            if (initial != null) {
              notifier.replaceGuidedRoute(
                route,
                initial,
                parkingDestination: parkingReplacement
                    ? (zoneId: row['zoneId'] as int? ?? 0, point: destination)
                    : null,
              );
            }
            await tester.pump();
            continue;
          }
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
        } else if (event == 'visual' && timeUs >= start && displayed != null) {
          final pose = displayed!;
          final nav = container.read(navigationProvider);
          final progress = pose.match == null
              ? null
              : nav?.preparedRoute?.progressAt(pose.match!);
          outputs.add({
            'tUs': timeUs,
            'event': 'visual',
            'latitude': pose.point.latitude,
            'longitude': pose.point.longitude,
            'visualMeters': progress,
            'trimMeters': progress ?? nav?.confirmedProgressMeters,
            'segment': pose.match?.segment,
          });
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
      poseSubscription.close();
      animation.dispose();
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
