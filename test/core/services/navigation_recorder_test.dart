import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile/core/services/diagnostic_storage.dart';
import 'package:mobile/core/services/navigation_recorder.dart';
import 'package:mobile/core/services/navigation_trace.dart';
import 'package:package_info_plus/package_info_plus.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late DiagnosticStorage storage;
  late NavigationRecorder recorder;
  setUp(() async {
    final directory = await Directory.systemTemp.createTemp('parktrack-trip-');
    addTearDown(() => directory.delete(recursive: true));
    storage = DiagnosticStorage(directory: directory);
    recorder = NavigationRecorder(storage);
    addTearDown(() async {
      await recorder.stop();
      recorder.dispose();
    });
    PackageInfo.setMockInitialValues(
      appName: 'ParkTrack',
      packageName: 'mobile',
      version: '2.0.0',
      buildNumber: '9',
      buildSignature: 'unrelated-private-value',
    );
  });

  test(
    'forced Fused is identified in the exported manifest',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      await recorder.start(markerLights: true, trafficLayer: false);
      await recorder.stop();
      final trip = (await recorder.savedTrips()).single;
      final archive = ZipDecoder().decodeBytes(await recorder.archive(trip.id));
      final manifest = jsonDecode(
        utf8.decode(archive.findFile('manifest.json')!.content),
      );
      expect(manifest['configuration']['forceFusedLocation'], isTrue);
    },
    skip: !const bool.fromEnvironment('FORCE_FUSED_LOCATION'),
  );

  test(
    'exports an ordered ZIP, samples poses, and ignores unlisted fields',
    () async {
      await recorder.start(markerLights: true, trafficLayer: false);
      final trace = NavigationTrace.sink!;
      trace('raw_location', {
        'source': 'browser',
        'measurementMs': 1,
        'accuracy': 5,
        'latitude': 61.1,
        'speed': double.nan,
        'authorization': 'private-header',
      }, false);
      trace('location_settings', {
        'wifiEnabled': true,
        'ssid': 'private-network',
      }, false);
      trace('visual', {'latitude': 61.1}, true);
      trace('visual', {'latitude': 61.2}, true);
      await recorder.stop();
      expect(NavigationTrace.sink, isNull);
      final trip = (await recorder.savedTrips()).single;
      expect(trip.complete, isTrue);
      final archive = ZipDecoder().decodeBytes(await recorder.archive(trip.id));
      final manifestText = utf8.decode(
        archive.findFile('manifest.json')!.content,
      );
      final manifest = jsonDecode(manifestText) as Map<String, dynamic>;
      final eventsText = utf8.decode(archive.findFile('events.jsonl')!.content);
      final events = const LineSplitter()
          .convert(eventsText)
          .map(jsonDecode)
          .toList();
      expect(manifest['droppedEvents'], {'visual': 1});
      expect(manifest['recovered'], isFalse);
      expect(manifestText, isNot(contains('unrelated-private-value')));
      expect(eventsText, isNot(contains('private-')));
      expect(events.map((event) => event['seq']), [0, 1, 2]);
      expect(events.first['speed'], isNull);
      await recorder.delete(trip.id);
      expect(await recorder.savedTrips(), isEmpty);
    },
  );

  test('recovers completed event lines after an interrupted write', () async {
    const id = '100';
    await storage.put(id, 'manifest.json', '{"version":1}');
    await storage.append(id, '{"event":"frames","seq":0}\n{"event":');
    expect((await recorder.savedTrips()).single.complete, isFalse);
    final archive = ZipDecoder().decodeBytes(await recorder.archive(id));
    final manifest = jsonDecode(
      utf8.decode(archive.findFile('manifest.json')!.content),
    );
    expect(manifest['recovered'], isTrue);
    expect(
      utf8.decode(archive.findFile('events.jsonl')!.content),
      '{"event":"frames","seq":0}\n',
    );
  });

  test(
    'records initial state, semantic actions, messages and bookmarks',
    () async {
      await recorder.start(
        markerLights: false,
        trafficLayer: true,
        initialState: {
          'location': {
            'accepted': {'source': 'android-gps', 'accuracy': 4},
          },
          'navigation': null,
          'warnings': null,
        },
      );
      recorder.recordInteraction(
        'route_requested',
        operationId: 'route-1',
        screen: 'map',
        action: 'request_route_options',
      );
      recorder.recordMessage(
        id: 'route_error',
        phase: 'shown',
        text: 'Route unavailable',
        severity: 'error',
      );
      recorder.bookmark(note: 'stationary observation');
      await recorder.stop();

      final trip = (await recorder.savedTrips()).single;
      final archive = ZipDecoder().decodeBytes(await recorder.archive(trip.id));
      final manifest =
          jsonDecode(utf8.decode(archive.findFile('manifest.json')!.content))
              as Map<String, dynamic>;
      final events = const LineSplitter()
          .convert(utf8.decode(archive.findFile('events.jsonl')!.content))
          .map((line) => jsonDecode(line) as Map<String, dynamic>)
          .toList();
      expect(manifest['schemaVersion'], 2);
      expect(
        events.map((event) => event['event']),
        containsAll(<String>[
          'location_state',
          'interaction',
          'user_message',
          'diagnostic_bookmark',
        ]),
      );
    },
  );
}
