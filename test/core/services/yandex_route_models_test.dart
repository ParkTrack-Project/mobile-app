import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile/core/services/yandex_web_route_models.dart';
import 'package:mobile/core/utils/nav_math.dart';
import 'package:yandex_mapkit/yandex_mapkit.dart';

void main() {
  test(
    'normalizes MapKit jam classes without treating missing traffic as free',
    () {
      expect(
        [
          'FREE',
          'LIGHT',
          'HARD',
          'VERY_HARD',
          'BLOCKED',
          'unknown',
        ].map(RouteTraffic.fromYandexJamType),
        [
          RouteTraffic.free,
          RouteTraffic.slow,
          RouteTraffic.heavy,
          RouteTraffic.jam,
          RouteTraffic.standstill,
          RouteTraffic.unknown,
        ],
      );
      expect(RouteTraffic.standstill.argb, RouteTraffic.jam.argb);
    },
  );
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('yandex_mapkit/yandex_driving');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test('preserves optional native traffic and U-turn metadata', () async {
    final geometry = {
      'polyline': {
        'points': [
          {'latitude': 61.0, 'longitude': 34.0},
          {'latitude': 61.0, 'longitude': 34.1},
          {'latitude': 61.1, 'longitude': 34.1},
          {'latitude': 61.1, 'longitude': 34.0},
        ],
      },
      'metadata': {
        'weight': {
          'time': {'value': 20.0, 'text': '20 s'},
          'timeWithTraffic': {'value': 30.0, 'text': '30 s'},
          'distance': {'value': 100.0, 'text': '100 m'},
        },
      },
    };
    messenger.setMockMethodCallHandler(channel, (_) async {
      return {
        'routes': [
          {
            ...geometry,
            'jamTypes': ['FREE', 'LIGHT', 'VERY_HARD'],
            'firstUTurnIndex': 1,
          },
          {
            ...geometry,
            'firstUTurnIndex': 0,
            'firstUTurnSegmentOffset': 0.0,
            'firstUTurnRight': false,
          },
          {
            ...geometry,
            'jamTypes': ['FREE', 'LIGHT', 'VERY_HARD'],
            'firstUTurnIndex': 1,
            'firstUTurnSegmentOffset': 0.5,
            'firstUTurnRight': true,
            'outgoingStreetNames': {
              1.25: 'Before split',
              1.5: 'At split',
              2.75: 'After split',
            },
            'maneuverPositions': [1.25, 1.5, 2.75],
          },
          geometry,
        ],
      };
    });

    final response = await YandexDriving.requestRoutes(
      points: const [],
      drivingOptions: const DrivingOptions(),
    ).result;
    final routes = response.routes!.map(YandexRoute.fromMapKit).toList();

    expect(routes.first.firstUTurnIndex, 1);
    expect(routes.first.firstUTurnRight, isNull);
    expect(routes.first.traffic, [
      RouteTraffic.free,
      RouteTraffic.slow,
      RouteTraffic.jam,
    ]);
    expect(routes[1].firstUTurnIndex, 0);
    expect(routes[1].firstUTurnRight, isFalse);
    expect(routes[1].originalPoints, isNull);
    expect(routes[1].points, routes.first.points);
    expect(routes[2].firstUTurnIndex, 2);
    expect(routes[2].firstUTurnRight, isTrue);
    expect(routes[2].outgoingStreetNames, {
      1.5: 'Before split',
      2.0: 'At split',
      3.75: 'After split',
    });
    expect(routes[2].maneuverPositions, [1.5, 2, 3.75]);
    expect(routes[2].originalPoints, routes.first.points);
    expect(() => routes[2].originalPoints!.clear(), throwsUnsupportedError);
    expect(routes[2].points[2].latitude, closeTo(61.05, 0.000001));
    expect(routes[2].points[2].longitude, 34.1);
    expect(routes[2].traffic, [
      RouteTraffic.free,
      RouteTraffic.slow,
      RouteTraffic.slow,
      RouteTraffic.jam,
    ]);
    expect(routes.last.firstUTurnIndex, isNull);
    expect(routes.last.traffic, isEmpty);
  });
}
