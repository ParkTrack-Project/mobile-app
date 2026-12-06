import 'package:flutter_test/flutter_test.dart';
import 'package:mobile/core/utils/maneuver_signal.dart';

void main() {
  late ManeuverSignalTracker tracker;
  var milliseconds = 0;

  String? update(double remaining, double speed, {bool reliable = true}) {
    milliseconds += 500;
    return tracker
        .update(
          remaining: remaining,
          speedMps: speed,
          speedAccuracy: .2,
          sampleMilliseconds: milliseconds,
          reliable: reliable,
        )
        ?.side;
  }

  test('waits to pass an intervening legal turn on the same side', () {
    tracker = ManeuverSignalTracker([
      (remaining: 120, left: false, right: true, side: null, leadSeconds: 0),
      (remaining: 90, left: false, right: false, side: 'right', leadSeconds: 4),
    ]);
    expect(update(137, 15), isNull);
    expect(update(124, 15), isNull);
    expect(update(117, 15), isNull);
    expect(update(113, 15), 'right');
    expect(update(88, 10), isNull);
    expect(update(95, 10), isNull);
  });

  test('allows an intervening opportunity on the opposite side', () {
    tracker = ManeuverSignalTracker([
      (remaining: 120, left: true, right: false, side: null, leadSeconds: 0),
      (remaining: 90, left: false, right: false, side: 'right', leadSeconds: 4),
    ]);
    expect(update(145, 15), isNull); // Requires a second speed sample.
    expect(update(138, 15), 'right');
  });

  test('uses speed, proximity, reliability and new route state', () {
    const maneuvers = [
      (
        remaining: 100.0,
        left: false,
        right: false,
        side: 'left',
        leadSeconds: 4.0,
      ),
    ];
    tracker = ManeuverSignalTracker(maneuvers);
    expect(update(145, 3), isNull);
    expect(update(143, 3), isNull); // Over ten seconds away.
    expect(update(109, 3), 'left');
    expect(update(108, 0), isNull);
    expect(update(107, 3, reliable: false), isNull);
    tracker = ManeuverSignalTracker(
      const [],
    ); // Reroute without supported topology.
    expect(update(106, 3), isNull);
  });

  test('closely spaced turns wait until the first maneuver is cleared', () {
    tracker = ManeuverSignalTracker([
      (remaining: 109, left: false, right: false, side: 'left', leadSeconds: 4),
      (
        remaining: 100,
        left: false,
        right: false,
        side: 'right',
        leadSeconds: 4,
      ),
    ]);
    expect(update(127, 5), isNull);
    expect(update(125, 5), 'left');
    expect(update(108, 5), isNull);
    expect(update(103, 5), 'right');
  });
}
