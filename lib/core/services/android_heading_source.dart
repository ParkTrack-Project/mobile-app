import 'package:flutter/services.dart';

abstract interface class HeadingSource {
  Stream<double> get headings;
}

class AndroidHeadingSource implements HeadingSource {
  const AndroidHeadingSource();

  static const _channel = EventChannel('com.parktrack.mobile/heading');

  @override
  Stream<double> get headings => _channel
      .receiveBroadcastStream()
      .where((value) => value is num)
      .map((value) => (value as num).toDouble())
      .where((value) => value.isFinite)
      .map((value) => ((value % 360) + 360) % 360);
}

double smoothCircularHeading(
  double next,
  double? previous, {
  double alpha = 0.25,
}) {
  final normalizedNext = ((next % 360) + 360) % 360;
  if (previous == null || !previous.isFinite) return normalizedNext;
  final difference = _headingDifference(normalizedNext, previous);
  return (previous + alpha * difference + 360) % 360;
}

double _headingDifference(double next, double previous) =>
    ((next - previous + 540) % 360) - 180;

class CompassHeadingFilter {
  double? _target;
  double? _displayed;

  bool addSample(double heading) {
    if (!heading.isFinite) return false;
    final normalized = smoothCircularHeading(heading, null);
    final target = _target;
    // Measure against the last accepted sample so slow turns still accumulate.
    if (target != null && _headingDifference(normalized, target).abs() < 1.5) {
      return false;
    }
    _target = normalized;
    return true;
  }

  double? advance() {
    final target = _target;
    final displayed = _displayed;
    if (target == null || displayed == target) return null;
    final next =
        displayed == null || _headingDifference(target, displayed).abs() < 0.25
        ? target
        : smoothCircularHeading(target, displayed, alpha: 0.45);
    return _displayed = next;
  }
}
