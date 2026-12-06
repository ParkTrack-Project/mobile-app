import 'package:flutter_test/flutter_test.dart';
import 'package:mobile/core/utils/nav_math.dart';
import 'package:mobile/core/utils/navigation_lanes.dart';
import 'package:yandex_mapkit/yandex_mapkit.dart';

void main() {
  const points = [
    Point(latitude: 0, longitude: 0),
    Point(latitude: 0.004, longitude: 0),
    Point(latitude: 0.004, longitude: 0.004),
  ];

  test('keeps explicit lane order, combined directions and route status', () {
    final signs = parseLaneSigns([
      [
        0.9,
        1.0,
        [
          [
            ['LEFT90'],
            false,
            false,
          ],
          [
            ['STRAIGHT_AHEAD', 'RIGHT90'],
            true,
            false,
          ],
          [
            ['RIGHT90'],
            true,
            true,
          ],
        ],
      ],
    ]);
    final lanes = signs.single.lanes;
    expect(lanes[0].use, LaneUse.other);
    expect(lanes[1].directions, [LaneDirection.straight, LaneDirection.right]);
    expect(lanes[1].use, LaneUse.permitted);
    expect(lanes[2].use, LaneUse.recommended);
  });

  test('hides unavailable and ambiguous lane data', () {
    expect(
      parseLaneSigns([
        [
          0.9,
          1.0,
          [
            [
              ['wrong'],
              true,
              true,
            ],
          ],
        ],
        [
          0.9,
          1.0,
          [
            [
              ['RIGHT90'],
              false,
              false,
            ],
          ],
        ],
      ]),
      isEmpty,
    );
  });

  test(
    'guidance appears shortly before its maneuver and expires afterwards',
    () {
      final prepared = PreparedRoute(points);
      final signs = parseLaneSigns([
        [
          0.9,
          1.0,
          [
            [
              ['right'],
              true,
              true,
            ],
          ],
        ],
      ]);
      final guide = RouteLaneIndex(prepared, signs);
      final turnRemaining = prepared.remainingAtRoutePosition(1)!;
      expect(guide.forTurn(turnRemaining + 350, 350), isEmpty);
      expect(guide.forTurn(turnRemaining + 90, 90), signs.single.lanes);
      expect(guide.forTurn(turnRemaining + 90, 65), isEmpty);
      expect(guide.forTurn(turnRemaining - 10, 0), isEmpty);
    },
  );
}
