import 'package:flutter_test/flutter_test.dart';
import 'package:mobile/core/utils/maneuver_signal.dart';
import 'package:mobile/core/utils/nav_math.dart';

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

  test(
    'signals exactly within 100 meters and survives small progress regressions',
    () {
      expect(
        maneuverSignalFor(const NavTurn(TurnDirection.left, 100.1), 0),
        isNull,
      );
      final command = maneuverSignalFor(
        const NavTurn(TurnDirection.left, 100),
        0,
      );
      expect(command?.side, 'left');
      expect(
        maneuverSignalFor(
          const NavTurn(TurnDirection.left, 102),
          0,
          previous: command,
        ),
        command,
      );
      expect(
        maneuverSignalFor(
          const NavTurn(TurnDirection.left, 102),
          1,
          previous: command,
        ),
        isNull,
      );
    },
  );

  test('switches to the next close turn and clears for arrival', () {
    final prior = maneuverSignalFor(
      const NavTurn(TurnDirection.slightLeft, 5),
      1,
    );
    expect(
      maneuverSignalFor(
        const NavTurn(TurnDirection.right, 20),
        2,
        previous: prior,
      )?.side,
      'right',
    );
    expect(
      maneuverSignalFor(
        const NavTurn(TurnDirection.arrive, 10),
        3,
        previous: prior,
      ),
      isNull,
    );
  });
}
