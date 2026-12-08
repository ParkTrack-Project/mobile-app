import 'dart:math' as math;

class HeadlightReach {
  static const timeout = Duration(seconds: 2);
  static const targets = [
    (0.0, .85),
    (20.0, .95),
    (40.0, 1.0),
    (60.0, 1.1),
    (90.0, 1.25),
  ];

  DateTime? _previous;
  double _filtered = 0;
  double multiplier = 1;

  static double lengthAt(double speedKmh) {
    if (!speedKmh.isFinite || speedKmh < 0) return 1;
    for (var i = 1; i < targets.length; i++) {
      final (end, endLength) = targets[i];
      if (speedKmh <= end) {
        final (start, startLength) = targets[i - 1];
        return startLength +
            (endLength - startLength) * (speedKmh - start) / (end - start);
      }
    }
    return targets.last.$2;
  }

  void reset() {
    _previous = null;
    multiplier = 1;
  }

  void update(
    DateTime time,
    double speed,
    double speedAccuracy,
    double accuracy,
  ) {
    if (!speed.isFinite ||
        speed < 0 ||
        !speedAccuracy.isFinite ||
        speedAccuracy < 0 ||
        speedAccuracy > 2.5 ||
        !accuracy.isFinite ||
        accuracy <= 0 ||
        accuracy > 25) {
      reset();
      return;
    }
    observe(time, speed);
  }

  void observe(DateTime time, double? speed) {
    if (speed == null) {
      reset();
      return;
    }
    final previous = _previous;
    if (previous != null && !time.isAfter(previous)) return;
    _previous = time;
    final elapsed = previous == null ? timeout : time.difference(previous);
    final seconds = elapsed.inMicroseconds / Duration.microsecondsPerSecond;
    final kmh = speed * 3.6;
    _filtered = elapsed >= timeout
        ? kmh
        : _filtered + (kmh - _filtered) * (1 - math.exp(-seconds / .65));
    multiplier = lengthAt(_filtered);
  }
}
