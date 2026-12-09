import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:mobile/core/services/navigation_trace.dart';
import 'package:mobile/core/services/preferred_location_service.dart';
import 'package:mobile/core/storage/location_storage.dart';

void main() {
  const grace = Duration(milliseconds: 40);

  test(
    'forced Fused feeds both live and one-shot consumers exclusively',
    () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      MockStreamHandlerEventSink? fused;
      messenger.setMockStreamHandler(
        const EventChannel('com.parktrack.mobile/fused_location'),
        MockStreamHandler.inline(onListen: (_, events) => fused = events),
      );
      final gps = StreamController<Position>.broadcast();
      final legacy = _position(1, 1, timestamp: _fixAfter(-1000));
      final network = _FakeNetworkSource(position: legacy);
      final storage = _FakeLocationStorage(position: legacy);
      final service = PreferredLocationService(
        platform: _FakeLocationPlatform(
          current: legacy,
          cached: legacy,
          stream: gps.stream,
        ),
        networkSource: network,
        storage: storage,
        networkStorage: storage,
        clock: () => _testNow,
      );
      final accepted = <Position>[];
      final rawSources = <String>{};
      NavigationTrace.sink = (event, fields, _) {
        if (event == 'raw_location') rawSources.add(fields['source'] as String);
      };
      final subscription = service.watchCurrentPosition().listen(accepted.add);
      addTearDown(() async {
        NavigationTrace.sink = null;
        debugDefaultTargetPlatformOverride = null;
        await subscription.cancel();
        await gps.close();
        await network.close();
      });
      await _flush();
      expect(await service.getLastKnownPosition(), isNull);
      final current = service.getCurrentPosition();
      await _flush();
      gps.add(legacy);
      network.add(legacy);
      await _flush();
      expect(accepted, isEmpty);
      expect(fused, isNotNull);

      void emit(Position fix) =>
          fused!.success({...fix.toJson(), 'provider': 'fused'});
      emit(_position(3, 3, timestamp: _fixAfter(-20000)));
      emit(_position(91, 3, timestamp: _fixAfter(-800)));
      emit(_position(3, 3, timestamp: _fixAfter(-700)));
      emit(_position(2, 2, timestamp: _fixAfter(-750)));
      emit(_position(4, 4, timestamp: _fixAfter(-200), isMocked: true));
      await _flush();
      gps.add(_position(5, 5, timestamp: _fixAfter(-100)));
      network.add(_position(6, 6, timestamp: _fixAfter(-100)));
      await _flush();

      expect((await current).latitude, 3);
      expect(accepted.map((fix) => fix.latitude), [3, 4]);
      expect(service.acceptedSource, 'android-fused');
      expect(await service.getLastKnownPosition(), same(accepted.last));
      expect(rawSources, {'android-fused', 'android-gps', 'android-network'});
      expect(storage.readCalls, 0);
      expect(storage.writeCalls, 0);
    },
    skip: !const bool.fromEnvironment('FORCE_FUSED_LOCATION'),
  );

  test(
    'isolates correlated GNSS and confirms delayed network across fallback updates',
    () async {
      final epoch = DateTime.utc(2025);
      var now = epoch;
      final input = StreamController<LocationInput>();
      final service = PreferredLocationService(
        preferAndroidNetwork: true,
        locationInput: input.stream,
        clock: () => now,
        initialAcceptedPosition: _position(1, 1, timestamp: epoch),
        initialAcceptedSource: 'android-fused',
      );
      final accepted = <Position>[];
      final decisions = <String>[];
      NavigationTrace.sink = (event, fields, _) {
        if (event == 'location_decision') {
          decisions.add(fields['reason'] as String);
        }
      };
      final subscription = service.watchCurrentPosition().listen(accepted.add);
      addTearDown(() async {
        NavigationTrace.sink = null;
        await subscription.cancel();
        await input.close();
      });
      Future<void> send(
        String provider,
        int received,
        int measured,
        double latitude, {
        int wallOffset = 0,
        int deviceClockShift = 0,
      }) async {
        now = epoch.add(Duration(milliseconds: received + deviceClockShift));
        final fix = AndroidProviderPosition({
          ..._position(
            latitude,
            1,
            accuracy: 58,
            timestamp: epoch.add(
              Duration(milliseconds: measured + wallOffset + deviceClockShift),
            ),
          ).toJson(),
          'provider': provider,
          'elapsed_realtime_ns': (100000 + measured) * 1000000,
          'received_elapsed_realtime_ns': (100000 + received) * 1000000,
          'received_wall_time_ms': now.millisecondsSinceEpoch,
        });
        input.add((
          source: 'android-$provider',
          position: fix,
          available: null,
        ));
        await _flush();
      }

      await send('gps', 1000, 1000, 1, wallOffset: 276000);
      await send('fused', 1010, 1000, 1.0002);
      expect(accepted, isEmpty);
      expect(service.recentAcceptedPosition, isNull);
      await send('network', 3500, 1500, 1.09);
      // Independent Fused is eligible, and cannot erase the network candidate.
      await send('fused', 3600, 3600, 1.0003);
      expect(accepted.single.latitude, 1.0003);
      await send('network', 3700, 1500, 1.09);
      await send('network', 3900, 500, 1.09);
      expect(accepted.length, 1);
      await send('network', 5000, 3000, 1.09001);
      expect(accepted.last.latitude, 1.09001);
      expect(service.recoveryRevision, 1);
      await send('fused', 5100, 5100, 1.0004);
      expect(accepted.length, 2);
      expect(
        decisions,
        containsAll([
          'correlated_gnss_anomaly',
          'duplicate_or_out_of_order',
          'recovered_from_previous_reference',
          'contradicted_by_confirmed_network',
        ]),
      );
      // A real clock step with a plausible independent fix keeps boot ordering.
      await send('fused', 6500, 6500, 1.09002, deviceClockShift: -60000);
      expect(accepted.last.latitude, 1.09002);
      expect(decisions.last, 'accepted_after_wall_clock_change');
    },
  );

  test('accepts the same coarse fix for parking and navigation', () async {
    final coarse = _position(1, 2, accuracy: 150, timestamp: DateTime.now());
    final platform = _FakeLocationPlatform(
      current: coarse,
      stream: Stream.value(coarse),
    );
    final service = PreferredLocationService(
      platform: platform,
      storage: _FakeLocationStorage(),
      preferAndroidNetwork: false,
      acquisitionTimeout: const Duration(milliseconds: 80),
    );
    final parking = service.acquirePosition(
      maximumAccuracy: LocationAccuracyPolicy.parking,
    );
    expect(
      identical(
        parking,
        service.acquirePosition(
          maximumAccuracy: LocationAccuracyPolicy.parking,
        ),
      ),
      isTrue,
    );
    expect(await parking, coarse);
    expect(
      await service.acquirePosition(
        maximumAccuracy: LocationAccuracyPolicy.navigationStart,
        current: coarse,
      ),
      coarse,
    );
    expect(platform.currentCalls, 0);
  });

  test(
    'ignores stale cache and untrustworthy accuracy and completes at the deadline',
    () async {
      final old = _position(
        1,
        2,
        timestamp: DateTime.now().subtract(const Duration(minutes: 2)),
      );
      final invalid = _position(
        1,
        2,
        accuracy: double.nan,
        timestamp: DateTime.now(),
      );
      final service = PreferredLocationService(
        platform: _FakeLocationPlatform(
          current: invalid,
          cached: old,
          stream: Stream.value(invalid),
        ),
        storage: _FakeLocationStorage(),
        preferAndroidNetwork: false,
        acquisitionTimeout: const Duration(milliseconds: 60),
      );
      await expectLater(
        service.acquirePosition(
          maximumAccuracy: LocationAccuracyPolicy.routePreview,
        ),
        throwsA(isA<PositionUpdateException>()),
      );
    },
  );

  test('returns Android network position without calling GPS', () async {
    final platform = _FakeLocationPlatform(current: _position(2, 2));
    final networkStorage = _FakeLocationStorage();
    final network = _FakeNetworkSource(
      position: _position(1, 1, accuracy: 150),
    );
    final service = PreferredLocationService(
      platform: platform,
      networkSource: network,
      storage: _FakeLocationStorage(),
      networkStorage: networkStorage,
      preferAndroidNetwork: true,
      networkFallbackDelay: grace,
    );

    final result = await service.getCurrentPosition();

    expect(result, _position(1, 1, accuracy: 150));
    expect(network.currentCalls, 1);
    expect(platform.currentCalls, 0);
    expect(platform.lastKnownCalls, 0);
    expect(networkStorage.position, _position(1, 1, accuracy: 150));
  });

  test('waits for the complete grace period before GPS fallback', () async {
    final platform = _FakeLocationPlatform(current: _position(2, 2));
    final service = PreferredLocationService(
      platform: platform,
      networkSource: _FakeNetworkSource(),
      storage: _FakeLocationStorage(),
      networkStorage: _FakeLocationStorage(),
      preferAndroidNetwork: true,
      networkFallbackDelay: grace,
    );
    final stopwatch = Stopwatch()..start();

    final result = await service.getCurrentPosition();

    expect(result, _position(2, 2));
    expect(stopwatch.elapsed, greaterThanOrEqualTo(grace));
    expect(platform.currentCalls, 1);
  });

  test('does not call Android channel on non-Android platforms', () async {
    final current = _position(2, 2);
    final platform = _FakeLocationPlatform(current: current);
    final network = _FakeNetworkSource(position: _position(1, 1));
    final service = PreferredLocationService(
      platform: platform,
      networkSource: network,
      storage: _FakeLocationStorage(),
      networkStorage: _FakeLocationStorage(),
      preferAndroidNetwork: false,
    );

    final result = await service.getCurrentPosition();

    expect(result, current);
    expect(network.currentCalls, 0);
    expect(platform.lastKnownCalls, 0);
  });

  test('keeps the non-Android cached fallback unchanged', () async {
    final cached = _position(3, 3);
    final platform = _FakeLocationPlatform(
      current: _position(2, 2),
      cached: cached,
      currentError: const PositionUpdateException('unavailable'),
    );
    final network = _FakeNetworkSource(position: _position(1, 1));
    final service = PreferredLocationService(
      platform: platform,
      networkSource: network,
      storage: _FakeLocationStorage(),
      networkStorage: _FakeLocationStorage(),
      preferAndroidNetwork: false,
    );

    expect(await service.getCurrentPosition(), cached);
    expect(network.currentCalls, 0);
    expect(platform.lastKnownCalls, 1);
  });

  test('prefers trusted network cache when fresh sources fail', () async {
    final trustedNetwork = _position(4, 4);
    final platform = _FakeLocationPlatform(
      current: _position(2, 2),
      cached: _position(3, 3),
      currentError: const PositionUpdateException('unavailable'),
    );
    final generalStorage = _FakeLocationStorage(position: _position(5, 5));
    final service = PreferredLocationService(
      platform: platform,
      networkSource: _FakeNetworkSource(),
      storage: generalStorage,
      networkStorage: _FakeLocationStorage(position: trustedNetwork),
      preferAndroidNetwork: true,
      networkFallbackDelay: Duration.zero,
    );

    final result = await service.getCurrentPosition();

    expect(result, trustedNetwork);
    expect(platform.lastKnownCalls, 0);
    expect(generalStorage.readCalls, 0);
  });

  test('falls back to system GPS cache after trusted network cache', () async {
    final systemCached = _position(3, 3);
    final generalStorage = _FakeLocationStorage(position: _position(4, 4));
    final service = PreferredLocationService(
      platform: _FakeLocationPlatform(
        current: _position(2, 2),
        cached: systemCached,
        currentError: const PositionUpdateException('unavailable'),
      ),
      networkSource: _FakeNetworkSource(),
      storage: generalStorage,
      networkStorage: _FakeLocationStorage(),
      preferAndroidNetwork: true,
      networkFallbackDelay: Duration.zero,
    );

    final result = await service.getCurrentPosition();

    expect(result, systemCached);
    expect(generalStorage.readCalls, 0);
  });

  test('rejects mocked fixes from both Android sources', () async {
    final trustedCached = _position(4, 4);
    final service = PreferredLocationService(
      platform: _FakeLocationPlatform(
        current: _position(2, 2, isMocked: true),
        cached: _position(3, 3, isMocked: true),
      ),
      networkSource: _FakeNetworkSource(
        position: _position(1, 1, isMocked: true),
      ),
      storage: _FakeLocationStorage(position: _position(5, 5, isMocked: true)),
      networkStorage: _FakeLocationStorage(position: trustedCached),
      preferAndroidNetwork: true,
      networkFallbackDelay: Duration.zero,
    );

    expect(await service.getCurrentPosition(), trustedCached);
  });

  test('throws when location permission remains denied', () async {
    final platform = _FakeLocationPlatform(
      current: _position(2, 2),
      permission: LocationPermission.denied,
      requestedPermission: LocationPermission.deniedForever,
    );
    final network = _FakeNetworkSource(position: _position(1, 1));
    final service = PreferredLocationService(
      platform: platform,
      networkSource: network,
      storage: _FakeLocationStorage(),
      networkStorage: _FakeLocationStorage(),
      preferAndroidNetwork: true,
    );

    expect(
      service.getCurrentPosition,
      throwsA(isA<PermissionDeniedException>()),
    );
    expect(network.currentCalls, 0);
  });

  test('brief network gaps keep the fallback subscription warm', () async {
    final network = _FakeNetworkSource();
    final gps = StreamController<Position>.broadcast(sync: true);
    final platform = _FakeLocationPlatform(
      current: _position(9, 9),
      stream: gps.stream,
    );
    final service = PreferredLocationService(
      platform: platform,
      networkSource: network,
      storage: _FakeLocationStorage(),
      networkStorage: _FakeLocationStorage(),
      preferAndroidNetwork: true,
      networkFallbackDelay: grace,
    );
    final received = <Position>[];
    final subscription = service.watchCurrentPosition().listen(received.add);
    await _flush();

    final fixes = [
      _position(1, 1),
      _position(1.00001, 1, timestamp: _fixAfter(1)),
      _position(1.00002, 1, timestamp: _fixAfter(2)),
    ];
    network.add(fixes[0]);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    network.add(fixes[1]);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    network.add(fixes[2]);
    await Future<void>.delayed(const Duration(milliseconds: 20));

    expect(platform.streamCalls, 1);
    expect(received, fixes);

    await subscription.cancel();
    await gps.close();
    await network.close();
  });

  test('map and navigation share the same preferred fix stream', () async {
    final network = _FakeNetworkSource();
    final gps = StreamController<Position>.broadcast(sync: true);
    final platform = _FakeLocationPlatform(
      current: _position(9, 9),
      stream: gps.stream,
    );
    final service = PreferredLocationService(
      platform: platform,
      networkSource: network,
      storage: _FakeLocationStorage(),
      networkStorage: _FakeLocationStorage(),
      preferAndroidNetwork: true,
      networkFallbackDelay: grace,
    );
    final mapFixes = <Position>[];
    final navFixes = <Position>[];
    final map = service.watchCurrentPosition().listen(mapFixes.add);
    final navigation = service.watchCurrentPosition().listen(navFixes.add);
    await _flush();

    expect(platform.streamCalls, 1);
    expect(network.watchCalls, 1);
    final liveFix = _position(1, 1);
    network.add(liveFix);
    gps.add(_position(2, 2));
    await _flush();
    expect(mapFixes, [liveFix]);
    expect(navFixes, [liveFix]);

    await navigation.cancel();
    final later = _position(1.00001, 1, timestamp: _fixAfter(1));
    network.add(later);
    await _flush();
    expect(mapFixes, [liveFix, later]);
    expect(navFixes, [liveFix]);

    await map.cancel();
    final reopened = service.watchCurrentPosition().listen((_) {});
    await _flush();
    expect(network.watchCalls, 2);
    await reopened.cancel();
    await gps.close();
    await network.close();
  });

  test('uses the first plausible fallback fix without a network fix', () async {
    final network = _FakeNetworkSource();
    final gps = StreamController<Position>.broadcast(sync: true);
    final platform = _FakeLocationPlatform(
      current: _position(9, 9),
      stream: gps.stream,
    );
    final service = PreferredLocationService(
      platform: platform,
      networkSource: network,
      storage: _FakeLocationStorage(),
      networkStorage: _FakeLocationStorage(),
      preferAndroidNetwork: true,
      networkFallbackDelay: grace,
    );
    final received = <Position>[];
    final subscription = service.watchCurrentPosition().listen(received.add);
    await _flush();

    expect(platform.streamCalls, 1);
    gps.add(_position(2, 2));
    await _flush();
    expect(received, [_position(2, 2)]);

    await subscription.cancel();
    await gps.close();
    await network.close();
  });

  test('falls back after the last good network fix goes quiet', () async {
    var now = _fixAfter(0);
    final network = _FakeNetworkSource();
    final gps = StreamController<Position>.broadcast(sync: true);
    final platform = _FakeLocationPlatform(
      current: _position(9, 9),
      stream: gps.stream,
    );
    final service = PreferredLocationService(
      platform: platform,
      networkSource: network,
      storage: _FakeLocationStorage(),
      networkStorage: _FakeLocationStorage(),
      preferAndroidNetwork: true,
      networkFallbackDelay: grace,
      clock: () => now,
    );
    final received = <Position>[];
    final subscription = service.watchCurrentPosition().listen(received.add);
    await _flush();
    network.add(_position(1, 1));
    await _flush();

    network.add(_position(1.1, 1.1, accuracy: 100));
    network.add(_position(1.2, 1.2, timestamp: _fixAfter(-60000)));
    now = _fixAfter(1200);
    final spoofed = _position(1.04, 1, timestamp: _fixAfter(1000));
    final fallback = _position(1.00001, 1, timestamp: _fixAfter(1150));
    gps.add(spoofed);
    gps.add(fallback);
    await _flush();
    expect(platform.streamCalls, 1);
    expect(received, [_position(1, 1), fallback]);

    await subscription.cancel();
    await gps.close();
    await network.close();
  });

  test('network recovery suppresses further GPS events immediately', () async {
    final network = _FakeNetworkSource();
    final gps = StreamController<Position>.broadcast(sync: true);
    final platform = _FakeLocationPlatform(
      current: _position(9, 9),
      stream: gps.stream,
    );
    final service = PreferredLocationService(
      platform: platform,
      networkSource: network,
      storage: _FakeLocationStorage(),
      networkStorage: _FakeLocationStorage(),
      preferAndroidNetwork: true,
      networkFallbackDelay: grace,
    );
    final received = <Position>[];
    final subscription = service.watchCurrentPosition().listen(received.add);
    await Future<void>.delayed(const Duration(milliseconds: 50));

    gps.add(_position(2, 2));
    final recovered = _position(2.00001, 2, timestamp: _fixAfter(1));
    network.add(recovered);
    gps.add(_position(2.00002, 2, timestamp: _fixAfter(2)));
    await _flush();

    expect(received, [_position(2, 2), recovered]);

    await subscription.cancel();
    await gps.close();
    await network.close();
  });

  test('mocked network event cannot postpone the GPS fallback', () async {
    final network = _FakeNetworkSource();
    final gps = StreamController<Position>.broadcast(sync: true);
    final platform = _FakeLocationPlatform(
      current: _position(9, 9),
      stream: gps.stream,
    );
    final service = PreferredLocationService(
      platform: platform,
      networkSource: network,
      storage: _FakeLocationStorage(),
      networkStorage: _FakeLocationStorage(),
      preferAndroidNetwork: true,
      networkFallbackDelay: grace,
    );
    final subscription = service.watchCurrentPosition().listen((_) {});
    await _flush();

    network.add(_position(1, 1, isMocked: true));
    await Future<void>.delayed(const Duration(milliseconds: 50));

    expect(platform.streamCalls, 1);

    await subscription.cancel();
    await gps.close();
    await network.close();
  });

  test('a coarse network fix wins over a precise spoofed fallback', () async {
    final network = _FakeNetworkSource();
    final fallback = StreamController<Position>.broadcast(sync: true);
    final service = PreferredLocationService(
      platform: _FakeLocationPlatform(
        current: _position(1, 1),
        stream: fallback.stream,
      ),
      networkSource: network,
      storage: _FakeLocationStorage(),
      networkStorage: _FakeLocationStorage(),
      preferAndroidNetwork: true,
      networkFallbackDelay: grace,
    );
    final fixes = <Position>[];
    final subscription = service.watchCurrentPosition().listen(fixes.add);
    await _flush();
    final coarse = _position(1, 1, accuracy: 150);
    network.add(coarse);
    await Future<void>.delayed(const Duration(milliseconds: 60));
    fallback.add(_position(1.06, 1, accuracy: 2, timestamp: _fixAfter(1)));
    fallback.add(_position(1, 1, accuracy: 2, timestamp: _fixAfter(2)));
    await _flush();
    expect(fixes, [coarse]);

    final recovered = _position(1.00001, 1, timestamp: _fixAfter(3));
    network.add(recovered);
    await _flush();
    expect(fixes, [coarse, recovered]);
    await subscription.cancel();
    await fallback.close();
    await network.close();
  });

  test('native channel explicitly owns NETWORK_PROVIDER updates', () {
    final source = File(
      'android/app/src/main/kotlin/com/parktrack/mobile/MainActivity.kt',
    ).readAsStringSync();

    expect(source, contains('"com.parktrack.mobile/network_location"'));
    expect(
      source,
      contains(
        'manager.requestLocationUpdates(\n'
        '                LocationManager.NETWORK_PROVIDER,',
      ),
    );
    expect(source, contains('manager.removeUpdates(listener)'));
    expect(source, contains('stopNetworkLocationUpdates()'));
  });

  test(
    'delayed network evidence guards future fixes without rewinding',
    () async {
      final start = DateTime.utc(2025);
      var now = start;
      final input = StreamController<LocationInput>();
      final service = PreferredLocationService(
        preferAndroidNetwork: true,
        locationInput: input.stream,
        clock: () => now,
      );
      final received = <Position>[];
      final subscription = service.watchCurrentPosition().listen(received.add);
      addTearDown(() async {
        await subscription.cancel();
        await input.close();
      });
      Future<Position> send(
        String source,
        int measured,
        double offset, {
        int? receivedAt,
      }) async {
        now = start.add(Duration(milliseconds: receivedAt ?? measured));
        final position = _position(
          1 + offset / 111195,
          1,
          timestamp: start.add(Duration(milliseconds: measured)),
          accuracy: 4,
        );
        input.add((source: source, position: position, available: null));
        await _flush();
        return position;
      }

      final first = await send('android-gps', 1000, 0);
      final second = await send('android-gps', 2000, 2);
      await send('android-network', 1300, 0, receivedAt: 2300);
      expect(received, [first, second]);
      await send('android-gps', 2400, 48);
      await send('android-fused', 2410, 48);
      expect(received, [first, second]);
      expect(service.reliability.value, LocationReliability.suspicious);
      final network = await send('android-network', 2500, 3);
      await send('android-gps', 2600, 4);
      final fallback = await send('android-gps', 3550, 5);
      expect(received, [first, second, network, fallback]);
    },
  );

  test(
    'recovers from an incorrect accepted reference without restarting',
    () async {
      final start = DateTime.utc(2025);
      var now = start.add(const Duration(seconds: 10));
      final input = StreamController<LocationInput>();
      final wrong = _position(58.390, 33.910, accuracy: 4, timestamp: start);
      final service = PreferredLocationService(
        preferAndroidNetwork: false,
        locationInput: input.stream,
        clock: () => now,
        initialAcceptedPosition: wrong,
        initialAcceptedSource: 'android-gps',
      );
      final received = <Position>[];
      final subscription = service.watchCurrentPosition().listen(received.add);
      addTearDown(() async {
        await subscription.cancel();
        await input.close();
      });

      for (var index = 1; index <= 3; index++) {
        now = start.add(Duration(seconds: 10 + index));
        input.add((
          source: 'android-gps',
          position: _position(
            59.934 + index * .00001,
            30.335,
            accuracy: 4,
            timestamp: now,
          ),
          available: null,
        ));
        await _flush();
      }

      expect(received.length, 1);
      expect(received.single.latitude, closeTo(59.93403, 0.000001));
      expect(service.recoveryRevision, 1);
      expect(service.diagnosticState()['recovery'], isA<Map>());
    },
  );
}

Future<void> _flush() => Future<void>.delayed(Duration.zero);

final _testNow = DateTime.now();

DateTime _fixAfter(int milliseconds) =>
    _testNow.add(Duration(milliseconds: milliseconds));

Position _position(
  double latitude,
  double longitude, {
  bool isMocked = false,
  double accuracy = 10,
  DateTime? timestamp,
}) => Position(
  longitude: longitude,
  latitude: latitude,
  timestamp: timestamp ?? _testNow,
  accuracy: accuracy,
  altitude: 0,
  altitudeAccuracy: 0,
  heading: 0,
  headingAccuracy: 0,
  speed: 0,
  speedAccuracy: 0,
  isMocked: isMocked,
);

class _FakeNetworkSource implements NetworkPositionSource {
  _FakeNetworkSource({this.position});

  final Position? position;
  final StreamController<NetworkPositionUpdate> _controller =
      StreamController<NetworkPositionUpdate>.broadcast(sync: true);
  int currentCalls = 0;
  int watchCalls = 0;

  void add(Position position) {
    _controller.add(
      NetworkPositionUpdate(providerAvailable: true, position: position),
    );
  }

  Future<void> close() => _controller.close();

  @override
  Future<Position?> getCurrentPosition() async {
    currentCalls++;
    return position;
  }

  @override
  Stream<NetworkPositionUpdate> watchPositions() {
    watchCalls++;
    return _controller.stream;
  }
}

class _FakeLocationPlatform implements LocationPlatformClient {
  _FakeLocationPlatform({
    required this.current,
    this.cached,
    this.currentError,
    this.stream = const Stream<Position>.empty(),
    this.permission = LocationPermission.whileInUse,
    this.requestedPermission = LocationPermission.whileInUse,
  });

  final Position current;
  final Position? cached;
  final Object? currentError;
  final Stream<Position> stream;
  final LocationPermission permission;
  final LocationPermission requestedPermission;

  int lastKnownCalls = 0;
  int currentCalls = 0;
  int streamCalls = 0;

  @override
  Future<LocationPermission> checkPermission() async => permission;

  @override
  Future<Position> getCurrentPosition({
    required LocationSettings locationSettings,
  }) async {
    currentCalls++;
    if (currentError case final error?) throw error;
    return current;
  }

  @override
  Stream<Position> getPositionStream({
    required LocationSettings locationSettings,
  }) {
    streamCalls++;
    return stream;
  }

  @override
  Future<Position?> getLastKnownPosition() async {
    lastKnownCalls++;
    return cached;
  }

  @override
  Future<bool> isLocationServiceEnabled() async => true;

  @override
  Future<LocationPermission> requestPermission() async => requestedPermission;
}

class _FakeLocationStorage implements LocationPositionStorage {
  _FakeLocationStorage({this.position});

  Position? position;
  int readCalls = 0;
  int writeCalls = 0;

  @override
  Future<void> clear() async => position = null;

  @override
  Future<Position?> read() async {
    readCalls++;
    return position;
  }

  @override
  Future<void> write(Position position) async {
    writeCalls++;
    this.position = position;
  }
}
