import 'package:flutter_test/flutter_test.dart';
import 'package:mobile/core/utils/maneuver_signal.dart';
import 'package:mobile/core/utils/nav_math.dart';
import 'package:yandex_mapkit/yandex_mapkit.dart';

void main() {
  test('blink phase stays at 90 flashes per minute without rounding drift', () {
    const expected = [
      (0, true, 333334),
      (333333, true, 1),
      (333334, false, 333333),
      (666666, false, 1),
      (666667, true, 333333),
      (59999999, false, 1),
      (60000000, true, 333334),
    ];
    for (final (micros, amberOn, nextPhaseMicros) in expected) {
      expect(maneuverSignalBlinkPhase(Duration(microseconds: micros)), (
        amberOn: amberOn,
        timeToNextPhase: Duration(microseconds: nextPhaseMicros),
      ));
    }
  });

  final route = PreparedRoute(const [
    Point(latitude: 0, longitude: 0),
    Point(latitude: 0, longitude: .001),
    Point(latitude: .001, longitude: .001),
    Point(latitude: .001, longitude: .002),
    Point(latitude: .002, longitude: .002),
  ]);
  final target = route.remainingAtRoutePosition(3)!;
  final intersection = route.remainingAtRoutePosition(2)!;

  test('native maneuver signals keep their distance threshold and latch', () {
    final tracker = ManeuverSignalTracker(route, const []);
    tracker.updateFromManeuver(const NavTurn(TurnDirection.left, 101), 3);
    expect(tracker.command, isNull);
    tracker.updateFromManeuver(const NavTurn(TurnDirection.left, 100), 3);
    expect(tracker.command?.side, SignalSide.left);
    tracker.updateFromManeuver(const NavTurn(TurnDirection.left, 104), 3);
    expect(tracker.command?.side, SignalSide.left);
    tracker.updateFromManeuver(null, 3);
    expect(tracker.command, isNull);
  });

  for (final side in SignalSide.values) {
    ManeuverSignalTracker tracker({
      bool earlierLeft = false,
      bool earlierRight = false,
      String maneuver = 'turn',
    }) => ManeuverSignalTracker(
      route,
      parseSignalTopology([
        [2, earlierLeft, earlierRight, null, null],
        [3, false, false, maneuver, side.name],
      ]),
    );

    Map<String, Object?> observe(
      ManeuverSignalTracker tracker,
      double remaining, {
      double? speed,
      bool matched = true,
      bool applicable = true,
    }) {
      late Map<String, Object?> diagnostic;
      tracker.update(
        remaining: remaining,
        speedMps: speed,
        reliableMatch: matched,
        applicable: applicable,
        trace: (data) => diagnostic = data,
      );
      return diagnostic;
    }

    test('${side.name} uses strict distance and time thresholds', () {
      final signal = tracker();
      final remaining = target + 64;
      final boundarySpeed = (remaining - target) / 8;
      expect(
        observe(signal, remaining, speed: boundarySpeed)['estimatedSeconds'],
        8,
      );
      expect(signal.command, isNull);
      observe(signal, target + 64, speed: 8.01);
      expect(signal.command?.side, side);
      observe(signal, target + 160, speed: 0, matched: false);
      expect(signal.command?.side, side);
      observe(signal, target - 1);
      expect(signal.command, isNull);
      observe(signal, target + 1);
      expect(signal.command, isNull);
    });

    test(
      '${side.name} falls back to distance at low, zero or unknown speed',
      () {
        for (final speed in [0.2, 0.0, null, double.nan]) {
          final signal = tracker();
          observe(signal, target + 50.01, speed: speed);
          expect(signal.command, isNull);
          observe(signal, target + 49.99, speed: speed);
          expect(signal.command?.side, side);
          observe(signal, target + 51, speed: 0);
          expect(signal.command?.side, side);
          observe(signal, target + 49, applicable: false);
          expect(signal.command, isNull);
        }
      },
    );

    test(
      '${side.name} waits for a same-side exit and ignores opposite exits',
      () {
        final blocked = tracker(
          earlierLeft: side == SignalSide.left,
          earlierRight: side == SignalSide.right,
        );
        final clear = tracker(
          earlierLeft: side == SignalSide.right,
          earlierRight: side == SignalSide.left,
        );
        final reason = observe(blocked, intersection + 2, speed: 16);
        expect(reason['activationReason'], 'intermediate_same_side_turn');
        expect(reason['intermediateSameSideTurnsMeters'], [2.0]);
        observe(clear, intersection + 2, speed: 16);
        expect(clear.command?.side, side);
        expect(blocked.command, isNull);
        observe(blocked, intersection - 0.1, speed: 16, matched: false);
        expect(blocked.command, isNull);
        observe(blocked, intersection - 0.1, speed: 16);
        expect(blocked.command?.side, side);
      },
    );

    test('${side.name} U-turn requires provider topology', () {
      final signal = tracker(maneuver: 'turn uturn');
      expect(observe(signal, target + 30)['maneuver'], 'turn uturn');
      expect(signal.command?.side, side);
      final missing = ManeuverSignalTracker(route, const []);
      expect(
        observe(missing, target + 10)['activationReason'],
        'topology_unavailable',
      );
      expect(missing.command, isNull);
    });
  }
}
