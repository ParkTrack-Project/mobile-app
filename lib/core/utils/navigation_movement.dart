import 'dart:collection';
import 'dart:math' as math;

import 'package:geolocator/geolocator.dart';
import 'package:yandex_mapkit/yandex_mapkit.dart';

import 'nav_math.dart';

class NavigationMovement {
  const NavigationMovement({
    this.speedMps,
    this.accelerationMps2,
    this.heading,
    this.stationary = false,
  });

  final double? speedMps;
  final double? accelerationMps2;
  final double? heading;
  final bool stationary;
}

typedef _Sample = ({Position fix, Point point, double? progress});

class NavigationMovementEstimator {
  static const hold = Duration(seconds: 2);
  final _history = Queue<_Sample>();
  String? _source;
  double? _speed;
  DateTime? _speedAt;
  double? _heading;

  void reset() {
    _history.clear();
    _source = null;
    _speed = null;
    _speedAt = null;
    _heading = null;
  }

  void routeChanged() => _history.clear();

  NavigationMovement update(
    Position fix,
    Point point, {
    required String source,
    double? progress,
    bool preferNativeMeasurements = false,
  }) {
    final switched = _source != source;
    if (switched) {
      _history.clear();
      _source = source;
    }
    final time = fix.timestamp;
    final speedAt = _speedAt;
    final speedAge = speedAt == null ? null : time.difference(speedAt);
    if (speedAge != null && speedAge > hold) _speed = null;
    while (_history.isNotEmpty &&
        time.difference(_history.first.fix.timestamp) >
            const Duration(seconds: 3)) {
      _history.removeFirst();
    }
    final origin = _history.firstOrNull;
    _history.add((fix: fix, point: point, progress: progress));
    if (_history.length > 32) _history.removeFirst();
    final native = fix.speed;
    final nativeReliable = preferNativeMeasurements
        ? native.isFinite && native >= 0
        : native.isFinite &&
              native > 0.25 &&
              native <= 65 &&
              fix.speedAccuracy.isFinite &&
              fix.speedAccuracy <= math.max(.8, native * .4) &&
              fix.accuracy <= 55;
    final seconds = origin == null
        ? 0.0
        : time.difference(origin.fix.timestamp).inMicroseconds / 1000000;
    final rawDistance = origin == null
        ? 0.0
        : navDistanceM(origin.point, point);
    final alongRoute = origin?.progress;
    final matched = progress != null && alongRoute != null;
    final distance = matched ? (progress - alongRoute).abs() : rawDistance;
    final uncertainty = math.max(
      fix.accuracy,
      origin?.fix.accuracy ?? fix.accuracy,
    );
    final noise = math.max(
      1.0,
      math.min(matched ? 4.0 : 12.0, uncertainty * .3),
    );
    final motion =
        seconds >= .65 && distance >= noise && distance / seconds <= 65;
    final stopped = preferNativeMeasurements && nativeReliable
        ? native <= .25
        : !nativeReliable &&
              seconds >= 2.2 &&
              uncertainty <= 30 &&
              distance <= math.max(.75, math.min(2.5, uncertainty * .15));
    final measured = nativeReliable
        ? native
        : motion
        ? distance / seconds
        : stopped
        ? 0.0
        : null;
    double? acceleration;
    if (measured != null) {
      final previous = _speed;
      final dt = speedAge == null ? 0.0 : speedAge.inMicroseconds / 1000000;
      final next = previous == null || stopped
          ? measured
          : previous + (measured - previous) * (dt * 2.0).clamp(.24, .8);
      if (!switched &&
          origin != null &&
          previous != null &&
          dt >= .15 &&
          dt <= 1.8) {
        final rate = (next - previous) / dt;
        if (rate.abs() <= 8) acceleration = rate;
      }
      _speed = next;
      _speedAt = time;
    }
    if (nativeReliable &&
        fix.heading.isFinite &&
        fix.heading >= 0 &&
        (preferNativeMeasurements
            ? !stopped && fix.heading < 360
            : native > 1.1 && fix.headingAccuracy <= 45)) {
      _heading = fix.heading;
    } else if (motion &&
        rawDistance >= noise &&
        !(preferNativeMeasurements && stopped)) {
      _heading = navBearingDeg(origin!.point, point);
    }
    return NavigationMovement(
      speedMps: _speed,
      accelerationMps2: acceleration,
      heading: _heading,
      stationary: stopped,
    );
  }
}
