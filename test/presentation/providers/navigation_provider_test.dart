import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:mobile/core/services/preferred_location_service.dart';
import 'package:mobile/core/services/yandex_web_route.dart';
import 'package:mobile/core/utils/maneuver_signal.dart';
import 'package:mobile/core/utils/nav_math.dart';
import 'package:mobile/presentation/providers/app_providers.dart';
import 'package:mobile/presentation/providers/navigation_provider.dart';
import 'package:yandex_mapkit/yandex_mapkit.dart';

const _route = [
  Point(latitude: 0, longitude: 0),
  Point(latitude: 0, longitude: 0.01),
];

void main() {
  test(
    'reroute context prefers moving heading and falls back to last heading',
    () {
      const context = NavigationRerouteContext(
        origin: Point(latitude: 0, longitude: 0),
        destination: Point(latitude: 1, longitude: 1),
        currentHeading: null,
        lastReliableHeading: 270,
        matchedSegment: 4,
        confirmedProgressMeters: 120,
      );
      expect(context.appliedHeading, 270);
      expect(context.matchedSegment, 4);
      expect(context.confirmedProgressMeters, 120);
      expect(
        const NavigationRerouteContext(
          origin: Point(latitude: 0, longitude: 0),
          destination: Point(latitude: 1, longitude: 1),
          currentHeading: 90,
          lastReliableHeading: 270,
          matchedSegment: null,
          confirmedProgressMeters: 0,
        ).appliedHeading,
        90,
      );
    },
  );

  test(
    'session traffic progress does not reset when remaining route changes',
    () {
      final first = _dataForProgress(
        remainingMeters: 800,
        sessionTravelledMeters: 200,
      );
      final rerouted = _dataForProgress(
        remainingMeters: 1200,
        sessionTravelledMeters: first.sessionTravelledMeters,
      );
      expect(navigationSessionProgress(first), closeTo(0.2, 1e-9));
      expect(navigationSessionProgress(rerouted), closeTo(1 / 7, 1e-9));
      expect(rerouted.sessionTravelledMeters, first.sessionTravelledMeters);
    },
  );

  late _Location location;
  late _Navigation navigation;
  late ProviderContainer container;
  late DateTime timestamp;
  const departure = Point(latitude: 0.004, longitude: 0.001);

  Future<void> start({Point? requestedOrigin, Point? initialPosition}) =>
      navigation.startNavigation(
        zoneId: 1,
        route: _route,
        initialPosition:
            initialPosition ?? const Point(latitude: 0, longitude: 0.001),
        requestedOrigin: requestedOrigin,
        totalSeconds: 100,
        totalMeters: 1112,
        destLat: _route.last.latitude,
        destLon: _route.last.longitude,
      );

  setUp(() async {
    location = _Location();
    navigation = _Navigation();
    timestamp = DateTime.now();
    container = ProviderContainer(
      overrides: [
        preferredLocationServiceProvider.overrideWithValue(location),
        navigationClockProvider.overrideWithValue(() => timestamp),
        navigationProvider.overrideWith(() => navigation),
      ],
    );
    container.read(navigationProvider.notifier);
    await start();
  });

  tearDown(() async {
    container.dispose();
    location.quarantine.dispose();
    await location.positions.close();
  });

  Future<NavigationData> fix(
    double offset, {
    double speed = 0,
    double bearing = 0,
    double accuracy = 5,
    double longitude = 0.001,
  }) async {
    timestamp = timestamp.add(const Duration(milliseconds: 500));
    final sample = Position(
      latitude: offset / 111195,
      longitude: longitude,
      timestamp: timestamp,
      accuracy: accuracy,
      altitude: 0,
      altitudeAccuracy: 0,
      heading: bearing,
      headingAccuracy: 5,
      speed: speed,
      speedAccuracy: 0.1,
    );
    location.latest = sample;
    location.positions.add(sample);
    await Future<void>.delayed(Duration.zero);
    return container.read(navigationProvider)!;
  }

  Future<NavigationData> sustainedDeviation(
    double offset, {
    double accuracy = 5,
    double longitude = 0.001,
  }) async {
    await fix(offset, accuracy: accuracy, longitude: longitude);
    await fix(offset, accuracy: accuracy, longitude: longitude);
    return fix(offset, accuracy: accuracy, longitude: longitude);
  }

  test('uses the 10/20 meter snapping hysteresis', () async {
    await start(
      initialPosition: const Point(latitude: 5 / 111195, longitude: 0.001),
    );
    expect(container.read(navigationProvider)!.isSnapped, isTrue);
    expect((await fix(20)).isSnapped, isTrue);
    final offLine = await fix(20.1);
    expect(offLine.isSnapped, isFalse);
    expect(offLine.currentPosition.latitude, 20.1 / 111195);
    expect(offLine.lines.first.points.first.latitude, 0);
    expect((await fix(20)).isSnapped, isFalse);
    expect((await fix(10.1)).isSnapped, isFalse);
    final snapped = await fix(10);
    expect(snapped.isSnapped, isTrue);
    expect(snapped.currentPosition, snapped.lines.first.points.first);
  });

  test(
    'reports unavailable speed until repeated fixes establish a stop',
    () async {
      final stopped = await fix(0);
      expect(stopped.fixId, isNotNull);
      expect(stopped.speedAvailable, isFalse);
      expect((await fix(0)).speedAvailable, isFalse);
      for (var index = 0; index < 3; index++) {
        await fix(0);
      }
      final later = await fix(0);
      expect(later.speedAvailable, isTrue);
      expect(later.movement.stationary, isTrue);
      expect((await fix(0, speed: 8, bearing: 90)).speedKmh, greaterThan(0));
    },
  );

  test(
    'reroutes beyond 30 meters after a sustained reliable deviation',
    () async {
      expect((await sustainedDeviation(30)).isOffRoute, isFalse);
      expect(navigation.requests, 0);
      expect((await fix(30.1)).isRecalculating, isFalse);
      final offRoute = await sustainedDeviation(31);
      expect(offRoute.isRecalculating, isTrue);
      expect(offRoute.isSnapped, isFalse);
      expect(offRoute.currentPosition.latitude, 31 / 111195);
      expect(navigation.requests, 1);
      final pending = await fix(35);
      expect(pending.isRecalculating, isTrue);
      expect(pending.isSnapped, isFalse);
      expect(pending.currentPosition.latitude, 35 / 111195);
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
    },
  );

  test(
    'manual request leaves guidance live and switches only with the current trusted fix',
    () async {
      final before = await fix(0);
      final previousFix = location.latest!;
      final token = navigation.beginAlternativeRequest()!;
      expect(navigation.beginAlternativeRequest(), isNull);
      final offRoute = await fix(50, speed: 8, bearing: 0);
      expect(offRoute.route, same(before.route));
      expect(navigation.requests, 0);
      final accepted = location.latest!;
      final replacement = YandexRoute(
        points: [
          Point(latitude: accepted.latitude, longitude: accepted.longitude),
          const Point(latitude: .001, longitude: .002),
          _route.last,
        ],
        durationSeconds: 210,
        distanceMeters: 1300,
        traffic: [RouteTraffic.slow, RouteTraffic.free],
        maneuverPositions: [1],
      );
      navigation.finishAlternativeRequest(token);
      expect(navigation.replaceGuidedRoute(replacement, previousFix), isFalse);
      expect(container.read(navigationProvider)!.route, same(before.route));
      expect(navigation.replaceGuidedRoute(replacement, accepted), isTrue);
      final switched = container.read(navigationProvider)!;
      expect(switched.route, replacement.points);
      expect(switched.speedKmh, offRoute.speedKmh);
      expect(switched.zoneId, before.zoneId);
      expect(switched.remainingSeconds, 210);
      expect(switched.lines.first.traffic, RouteTraffic.slow);
      expect(navigation.requests, 0);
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

      final joined = await fix(0, longitude: .0001);
      expect(joined.isSnapped, isTrue);
      expect(joined.distanceToRouteStart, isNull);
      expect(joined.remainingMeters, lessThan(waiting.remainingMeters));
      expect(
        (await sustainedDeviation(70, longitude: .0001)).isRecalculating,
        isTrue,
      );
      expect(navigation.requests, 1);
    },
  );

  test(
    'a fix outside the approach corridor still triggers rerouting',
    () async {
      await start(requestedOrigin: departure, initialPosition: departure);
      expect((await sustainedDeviation(520)).isRecalculating, isTrue);
      expect(navigation.requests, 1);
    },
  );

  test('holds the last travel direction at a stop', () async {
    expect((await fix(0)).hasMoved, isFalse);
    final driving = await fix(0, speed: 12, bearing: 87);
    expect(driving.hasMoved, isTrue);
    expect(driving.heading, 87);
    final repeatedCoordinate = await fix(0, bearing: 260);
    expect(repeatedCoordinate.speedKmh, driving.speedKmh);
    for (var index = 0; index < 3; index++) {
      await fix(0, bearing: 260);
    }
    final stopped = await fix(0, bearing: 260);
    expect(stopped.speedKmh, 0);
    expect(stopped.heading, 87);
  });

  test('only repeated fresh destination fixes complete navigation', () async {
    await start(initialPosition: const Point(latitude: 0, longitude: 0.00985));
    Future<void> atDestination(Duration gap, {double accuracy = 5}) async {
      timestamp = timestamp.add(gap);
      location.positions.add(
        Position(
          latitude: _route.last.latitude,
          longitude: _route.last.longitude,
          timestamp: timestamp,
          accuracy: accuracy,
          altitude: 0,
          altitudeAccuracy: 0,
          heading: -1,
          headingAccuracy: 0,
          speed: -1,
          speedAccuracy: 0,
        ),
      );
      await Future<void>.delayed(Duration.zero);
    }

    await atDestination(const Duration(milliseconds: 400), accuracy: 60);
    expect(navigation.completedByArrival, isFalse);
    await atDestination(const Duration(milliseconds: 400));
    expect(container.read(navigationProvider), isNotNull);
    await atDestination(const Duration(milliseconds: 700));
    expect(navigation.completedByArrival, isTrue);
    expect(container.read(navigationProvider), isNull);
  });

  test('coarse fixes hold guidance and never trigger rerouting', () async {
    final reliable = await fix(0);
    final lost = await fix(160, accuracy: 150);
    expect(lost.locationUncertain, isFalse);
    expect(lost.currentPosition, isNot(reliable.currentPosition));
    expect(lost.remainingMeters, reliable.remainingMeters);
    expect(lost.cursorForecast, isNull);
    expect(navigation.requests, 0);
    expect((await fix(0, accuracy: 50)).locationUncertain, isFalse);
    expect(
      (await sustainedDeviation(100, accuracy: 25)).isRecalculating,
      isTrue,
    );
    expect(navigation.requests, 1);
  });

  test('a reroute can supply an explicit U-turn before the next fix', () async {
    final recalculating = await sustainedDeviation(70);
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
    'signals survive location loss and reevaluate after confirmed deviation',
    () async {
      await navigation.startNavigation(
        zoneId: 1,
        route: const [
          Point(latitude: 0, longitude: 0),
          Point(latitude: 0, longitude: .0013),
          Point(latitude: .002, longitude: .0013),
          Point(latitude: 0, longitude: .01),
        ],
        initialPosition: const Point(latitude: 0, longitude: .001),
        initialFixAt: timestamp,
        totalSeconds: 100,
        totalMeters: 1200,
        destLat: 0,
        destLon: .01,
        signalTopology: const [
          (
            position: 1,
            left: false,
            right: false,
            maneuver: 'turn left',
            side: SignalSide.left,
          ),
        ],
      );
      final oldSignal = (await fix(0)).maneuverSignal;
      expect(oldSignal?.side, 'left');

      location.quarantine.value = true;
      final uncertain = container.read(navigationProvider)!;
      expect(uncertain.locationUncertain, isTrue);
      expect(uncertain.maneuverSignal, oldSignal);

      location.quarantine.value = false;
      expect((await fix(0)).maneuverSignal, oldSignal);

      final recalculating = await sustainedDeviation(70);
      expect(recalculating.isRecalculating, isTrue);
      expect(recalculating.maneuverSignal, isNull);
      final start = recalculating.currentPosition;
      navigation.response.complete(
        YandexRoute(
          points: [
            start,
            Point(latitude: start.latitude, longitude: start.longitude + .0002),
            const Point(latitude: 0, longitude: .01),
          ],
          durationSeconds: 100,
          distanceMeters: 1200,
          signalTopology: const [
            (
              position: 1,
              left: false,
              right: false,
              maneuver: 'turn right',
              side: SignalSide.right,
            ),
          ],
        ),
      );
      await Future<void>.delayed(Duration.zero);
      final replacement = container.read(navigationProvider)!.maneuverSignal;
      expect(replacement?.side, 'right');
      expect(replacement?.key, isNot(oldSignal?.key));
    },
  );

  test(
    'an unjoined reroute can recalculate promptly after a new deviation',
    () async {
      final deviation = await sustainedDeviation(31);
      final entry = deviation.currentPosition;
      navigation.response.complete(
        YandexRoute(
          points: [
            entry,
            Point(latitude: entry.latitude, longitude: entry.longitude + .001),
            _route.last,
          ],
          durationSeconds: 100,
          distanceMeters: 1200,
        ),
      );
      await Future<void>.delayed(Duration.zero);
      expect(container.read(navigationProvider)!.isSnapped, isTrue);
      for (var index = 0; index < 17; index++) {
        await fix(70 + 5.0 * index);
      }
      expect(navigation.requests, greaterThanOrEqualTo(2));
      for (var index = 0; index < 12; index++) {
        await fix(155 + 10.0 * index);
      }
      expect(navigation.requests, greaterThanOrEqualTo(2));
    },
  );

  test('a confirmed route supersedes an in-flight automatic reroute', () async {
    await fix(0);
    final progressed = await fix(0, longitude: .0011, speed: 10, bearing: 90);
    expect(progressed.sessionTravelledMeters, greaterThan(0));
    final pending = await sustainedDeviation(70);
    expect(pending.isRecalculating, isTrue);
    final accepted = location.latest!;
    const destination = Point(latitude: .002, longitude: .01);
    final replacement = YandexRoute(
      points: [pending.currentPosition, destination],
      durationSeconds: 100,
      distanceMeters: 1000,
    );
    expect(
      navigation.replaceGuidedRoute(
        replacement,
        accepted,
        parkingDestination: (zoneId: 2, point: destination),
      ),
      isTrue,
    );
    final replaced = container.read(navigationProvider)!;
    expect(replaced.zoneId, 2);
    expect(navigation.destination, destination);
    expect(replaced.sessionTravelledMeters, pending.sessionTravelledMeters);
    navigation.response.complete(
      const YandexRoute(
        points: _route,
        durationSeconds: 80,
        distanceMeters: 1000,
      ),
    );
    await Future<void>.delayed(Duration.zero);
    expect(container.read(navigationProvider)!.route, replacement.points);
    expect(container.read(navigationProvider)!.zoneId, 2);
    expect(container.read(navigationProvider)!.isRecalculating, isFalse);
  });

  test(
    'failed reroute preserves the current route with a compact status',
    () async {
      final active = await fix(0);
      final pending = await sustainedDeviation(100);
      expect(pending.route, same(active.route));
      expect(pending.isRecalculating, isTrue);
      await fix(102);
      expect(navigation.requests, 1);

      navigation.response.completeError(TimeoutException('synthetic timeout'));
      await Future<void>.delayed(Duration.zero);
      final failed = container.read(navigationProvider)!;
      expect(failed.route, same(active.route));
      expect(failed.isRecalculating, isFalse);
      expect(failed.rerouteFailed, isTrue);
    },
  );

  test('forecast is visual only and stops after stationary evidence', () async {
    final moving = await fix(0, speed: 12, bearing: 90);
    expect(moving.cursorForecast?.path.last.longitude, greaterThan(0.001));
    expect(moving.currentPosition.longitude, closeTo(0.001, 1e-9));
    expect(moving.isOffRoute, isFalse);

    for (var index = 0; index < 4; index++) {
      await fix(0, bearing: 90);
    }
    final stopped = await fix(0, bearing: 90);
    expect(stopped.cursorForecast, isNull);
    expect(stopped.fixId, isNot(moving.fixId));
  });
}

NavigationData _dataForProgress({
  required double remainingMeters,
  required double sessionTravelledMeters,
}) => NavigationData(
  zoneId: 1,
  route: const [],
  remainingMeters: remainingMeters,
  sessionTravelledMeters: sessionTravelledMeters,
  remainingSeconds: 100,
  speedKmh: 0,
  currentPosition: const Point(latitude: 0, longitude: 0),
  heading: 0,
);

class _Location extends PreferredLocationService {
  final positions = StreamController<Position>.broadcast();
  final quarantine = ValueNotifier(false);
  Position? latest;

  @override
  ValueListenable<bool> get referenceQuarantine => quarantine;

  @override
  bool get quarantinedReference => quarantine.value;

  @override
  Position? get recentAcceptedPosition => latest;

  @override
  Stream<Position> watchCurrentPosition() => positions.stream;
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
