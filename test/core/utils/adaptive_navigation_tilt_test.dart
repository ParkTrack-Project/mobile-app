import 'package:flutter_test/flutter_test.dart';
import 'package:mobile/core/utils/adaptive_navigation_tilt.dart';
import 'package:mobile/core/utils/nav_math.dart';

void main() {
  test('keeps 2D and invalid fixes at neutral tilt', () {
    final controller = AdaptiveNavigationTilt();
    expect(_tilt(controller, 1000, enabled: false), 0);
    expect(_tilt(controller, 2000, reliable: false), 0);
    expect(_tilt(controller, 3000, speed: 0), 0);
  });

  test('looks further ahead at speed and levels out before a complex turn', () {
    final controller = AdaptiveNavigationTilt();
    final fast = _tilt(controller, 1000);
    expect(fast, inInclusiveRange(25, 45));
    final firstTurnStep = _tilt(
      controller,
      2000,
      turn: const NavTurn(TurnDirection.uTurn, 14),
    );
    final secondTurnStep = _tilt(
      controller,
      3000,
      turn: const NavTurn(TurnDirection.uTurn, 14),
    );
    expect(firstTurnStep, lessThan(fast));
    expect(secondTurnStep, lessThan(firstTurnStep));
    expect(_tilt(controller, 4000), greaterThan(secondTurnStep));
  });

  test('throttles stale or redundant targets and resets for a new session', () {
    final controller = AdaptiveNavigationTilt();
    final fast = _tilt(controller, 1000);
    expect(_tilt(controller, 1060, speed: 8), fast);
    expect(_tilt(controller, 950, speed: 8), fast);
    controller.reset();
    expect(_tilt(controller, 1200, speed: 0), 0);
  });
}

double _tilt(
  AdaptiveNavigationTilt controller,
  int milliseconds, {
  bool enabled = true,
  bool reliable = true,
  double speed = 92,
  NavTurn? turn,
}) => controller.update(
  enabled: enabled,
  fixTime: Duration(milliseconds: milliseconds),
  speedKmh: speed,
  nextTurn: turn,
  viewportHeight: 450,
  reliable: reliable,
);
