import 'package:flutter_test/flutter_test.dart';
import 'package:mobile/core/utils/adaptive_navigation_zoom.dart';
import 'package:mobile/core/utils/nav_math.dart';

void main() {
  test('uses the existing zoom until there is a reliable driving fix', () {
    final controller = AdaptiveNavigationZoom();
    expect(_target(controller, 0, speed: double.nan), 17);
    expect(_target(controller, 1000, speed: 0), 17);
    expect(_target(controller, 2000, speed: 95, available: false), 17);
  });

  test('opens the view on a fast straight and closes it for a turn', () {
    final controller = AdaptiveNavigationZoom();
    final wide = _target(controller, 1000, speed: 90);
    double approaching(int ms) => _target(
      controller,
      ms,
      speed: 90,
      turn: const NavTurn(TurnDirection.right, 25),
      followingTurnSpacing: 70,
    );
    final beginningOfApproach = approaching(2000);
    final close = approaching(3000);
    expect(wide, lessThan(17));
    expect(beginningOfApproach, inExclusiveRange(wide, 17));
    expect(close, greaterThan(17));
    expect(_target(controller, 4000, speed: 90), inExclusiveRange(wide, close));
  });

  test('retains the zoom through brief jitter and ignores older fixes', () {
    final controller = AdaptiveNavigationZoom();
    final wide = _target(controller, 1000, speed: 85);
    expect(_target(controller, 1090, speed: 70), wide);
    expect(_target(controller, 900, speed: 5), wide);
    expect(_target(controller, 1700, speed: 84), wide);
    controller.reset();
    expect(_target(controller, 1900, speed: 10), 17);
  });
}

double _target(
  AdaptiveNavigationZoom controller,
  int milliseconds, {
  required double speed,
  NavTurn? turn,
  double? followingTurnSpacing,
  bool available = true,
}) => controller.update(
  fixTime: Duration(milliseconds: milliseconds),
  speedKmh: speed,
  nextTurn: turn,
  followingTurnSpacing: followingTurnSpacing,
  viewportHeight: 450,
  available: available,
  neutralZoom: 17,
);
