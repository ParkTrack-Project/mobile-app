import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:mobile/core/localization/app_localizations.dart';
import 'package:mobile/core/services/preferred_location_service.dart';
import 'package:mobile/core/services/yandex_web_route.dart';
import 'package:mobile/core/utils/nav_math.dart';
import 'package:mobile/presentation/providers/app_providers.dart';
import 'package:mobile/presentation/providers/navigation_provider.dart';
import 'package:yandex_mapkit/yandex_mapkit.dart';

const _route = [
  Point(latitude: 0, longitude: 0),
  Point(latitude: 0, longitude: 0.01),
];

void main() {
  late _Location location;
  late _Navigation navigation;
  late ProviderContainer container;
  late DateTime timestamp;
  const departure = Point(latitude: 0.004, longitude: 0.001);

  Future<void> start({Point? requestedOrigin, Point? initialPosition}) =>
      navigation.startNavigation(
        zoneId: 1,
        route: _route,
        initialPosition: initialPosition ?? _route.first,
        requestedOrigin: requestedOrigin,
        totalSeconds: 100,
        totalMeters: 1112,
        destLat: _route.last.latitude,
        destLon: _route.last.longitude,
        s: AppStrings.en,
      );

  setUp(() async {
    location = _Location();
    navigation = _Navigation();
    timestamp = DateTime.now();
    container = ProviderContainer(
      overrides: [
        preferredLocationServiceProvider.overrideWithValue(location),
        navigationProvider.overrideWith(() => navigation),
      ],
    );
    container.read(navigationProvider.notifier);
    await start();
  });

  tearDown(() async {
    container.dispose();
    await location.positions.close();
  });

  Future<NavigationData> fix(
    double offset, {
    double speed = 0,
    double bearing = 0,
    double accuracy = 5,
  }) async {
    timestamp = timestamp.add(const Duration(milliseconds: 500));
    location.positions.add(
      Position(
        latitude: offset / 111195,
        longitude: 0.001,
        timestamp: timestamp,
        accuracy: accuracy,
        altitude: 0,
        altitudeAccuracy: 0,
        heading: bearing,
        headingAccuracy: 5,
        speed: speed,
        speedAccuracy: 0.1,
      ),
    );
    await Future<void>.delayed(Duration.zero);
    return container.read(navigationProvider)!;
  }

  test('snaps within 30 meters and releases past 40 meters', () async {
    expect((await fix(35)).isSnapped, isTrue);
    final offLine = await fix(41);
    expect(offLine.isSnapped, isFalse);
    expect(offLine.currentPosition.latitude, greaterThan(0));
    expect(offLine.lines.first.points.first.latitude, 0);
    expect((await fix(35)).isSnapped, isFalse);
    final snapped = await fix(29);
    expect(snapped.isSnapped, isTrue);
    expect(snapped.currentPosition, snapped.lines.first.points.first);
  });

  test('requests one reroute on the first fix beyond 60 meters', () async {
    expect((await fix(59)).isOffRoute, isFalse);
    expect(navigation.requests, 0);
    expect((await fix(61)).isRecalculating, isTrue);
    expect(navigation.requests, 1);
    expect((await fix(70)).isRecalculating, isTrue);
    expect(navigation.requests, 1);

    navigation.stop();
    navigation.response.complete(
      const YandexRoute(
        points: _route,
        durationSeconds: 100,
        distanceMeters: 1112,
      ),
    );
    await Future<void>.delayed(Duration.zero);
    expect(container.read(navigationProvider), isNull);
  });

  test(
    'reuses unchanged stopped guidance when no maneuver signal is active',
    () async {
      final stopped = await fix(0);
      expect(stopped.fixId, isNotNull);
      final next = await fix(0);
      final later = await fix(0);
      expect(identical(next, stopped) || identical(later, next), isTrue);
      expect(await fix(0, speed: 8, bearing: 90), isNot(same(stopped)));
    },
  );

  test(
    'approaches a snapped departure and reroutes after joining the road',
    () async {
      await start(requestedOrigin: departure, initialPosition: departure);
      final waiting = await fix(444);
      expect(waiting.distanceToRouteStart, greaterThan(400));
      expect(waiting.isOffRoute, isFalse);
      expect(waiting.isSnapped, isFalse);
      expect(waiting.lines.first.points.first, _route.first);
      expect(waiting.nextTurn, isNull);
      expect(navigation.requests, 0);

      final joined = await fix(0);
      expect(joined.isSnapped, isTrue);
      expect(joined.distanceToRouteStart, isNull);
      expect(joined.remainingMeters, lessThan(waiting.remainingMeters));
      expect((await fix(70)).isRecalculating, isTrue);
      expect(navigation.requests, 1);
    },
  );

  test(
    'a fix outside the approach corridor still triggers rerouting',
    () async {
      await start(requestedOrigin: departure, initialPosition: departure);
      expect((await fix(520)).isRecalculating, isTrue);
      expect(navigation.requests, 1);
    },
  );

  test('holds the last travel direction at a stop', () async {
    expect((await fix(0)).hasMoved, isFalse);
    final driving = await fix(0, speed: 12, bearing: 87);
    expect(driving.hasMoved, isTrue);
    expect(driving.heading, 87);
    final stopped = await fix(0, bearing: 260);
    expect(stopped.speedKmh, 0);
    expect(stopped.heading, 87);
  });

  test('coarse fixes hold guidance and never trigger rerouting', () async {
    final reliable = await fix(0);
    final lost = await fix(160, accuracy: 150);
    expect(lost.locationUncertain, isTrue);
    expect(lost.currentPosition, reliable.currentPosition);
    expect(lost.remainingMeters, reliable.remainingMeters);
    expect(lost.cursorForecast, isNull);
    expect(navigation.requests, 0);
    expect((await fix(0, accuracy: 50)).locationUncertain, isTrue);
    expect((await fix(0, accuracy: 50)).locationUncertain, isFalse);
    expect((await fix(100, accuracy: 25)).isRecalculating, isTrue);
    expect(navigation.requests, 1);
  });

  test('a reroute can supply an explicit U-turn before the next fix', () async {
    final recalculating = await fix(61, speed: 10, bearing: 90);
    final start = recalculating.currentPosition;
    navigation.response.complete(
      YandexRoute(
        points: [
          start,
          Point(latitude: start.latitude, longitude: start.longitude + 0.001),
          Point(
            latitude: start.latitude + 0.001,
            longitude: start.longitude + 0.002,
          ),
          _route.last,
        ],
        durationSeconds: 120,
        distanceMeters: 1200,
        firstUTurnIndex: 1,
        firstUTurnRight: true,
      ),
    );
    await Future<void>.delayed(Duration.zero);

    final rerouted = container.read(navigationProvider)!;
    expect(rerouted.nextTurn?.direction, TurnDirection.uTurn);
    expect(rerouted.nextTurn?.uTurnRight, isTrue);
    expect(rerouted.fixId, isNull);
    expect(rerouted.isRecalculating, isFalse);
  });

  test(
    'forecast is visual only and stops with the next stationary fix',
    () async {
      final moving = await fix(0, speed: 12, bearing: 90);
      expect(moving.cursorForecast?.path.last.longitude, greaterThan(0.001));
      expect(moving.currentPosition.longitude, closeTo(0.001, 1e-9));
      expect(moving.isOffRoute, isFalse);

      final stopped = await fix(0, bearing: 90);
      expect(stopped.cursorForecast, isNull);
      expect(stopped.fixId, isNot(moving.fixId));
    },
  );
}

class _Location extends PreferredLocationService {
  final positions = StreamController<Position>.broadcast();

  @override
  Stream<Position> watchCurrentPosition({
    LocationSettings? locationSettings,
    bool preferNetworkInitialFix = false,
    bool preferPreciseStream = false,
  }) => positions.stream;
}

class _Navigation extends NavigationNotifier {
  final response = Completer<YandexRoute>();
  int requests = 0;

  @override
  Future<YandexRoute?> requestRoute(Point from, Point to) {
    requests++;
    return response.future;
  }
}
