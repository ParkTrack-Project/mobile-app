import 'dart:math' as math;

/// Converts timestamped GPS speed samples into a normalized brake contribution.
class BrakeLightController {
  static const activation = -1.2;
  static const release = -.6;
  static const minimumBraking = Duration(milliseconds: 300);
  static const sampleTimeout = Duration(seconds: 2);
  static const _filterSeconds = .28;
  static const _maximumSpeedError = 2.5;
  static const _maximumPositionError = 25.0;

  DateTime? _previousTime;
  DateTime? _brakingSince;
  double _filtered = 0;
  double _lastSpeed = 0;
  double intensity = 0;

  double observe({
    required DateTime time,
    required double? speed,
    required double? acceleration,
  }) {
    if (speed == null || acceleration == null) {
      reset();
      return intensity;
    }
    if (acceleration <= -.72) {
      _brakingSince ??= time;
      if (time.difference(_brakingSince!) >= minimumBraking) {
        intensity = ((-acceleration - .35) / 2.5).clamp(.32, 1);
      }
    } else if (acceleration > -.32 && speed > .45) {
      _brakingSince = null;
      intensity = 0;
    }
    return intensity;
  }

  void reset() {
    _previousTime = null;
    _brakingSince = null;
    intensity = 0;
  }

  double update({
    required DateTime time,
    required double speed,
    required double speedError,
    required double positionError,
    required double displacement,
  }) {
    if (!speed.isFinite ||
        speed < 0 ||
        !speedError.isFinite ||
        speedError < 0 ||
        speedError > _maximumSpeedError ||
        !positionError.isFinite ||
        positionError <= 0 ||
        positionError > _maximumPositionError) {
      reset();
      return intensity;
    }

    final previous = _previousTime;
    if (previous != null && !time.isAfter(previous)) return intensity;
    _previousTime = time;
    final elapsed = previous == null
        ? Duration.zero
        : time.difference(previous);
    final seconds = elapsed.inMicroseconds / Duration.microsecondsPerSecond;
    final plausibleDistance =
        math.max(speed, _lastSpeed) * seconds + 2 * positionError + 8;
    if (previous == null ||
        elapsed >= sampleTimeout ||
        !displacement.isFinite ||
        displacement > plausibleDistance) {
      _filtered = _lastSpeed = speed;
      _brakingSince = null;
      return intensity = 0;
    }

    final lastFiltered = _filtered;
    _filtered +=
        (speed - _filtered) * (1 - math.exp(-seconds / _filterSeconds));
    _lastSpeed = speed;
    final deceleration = (_filtered - lastFiltered) / seconds;
    if (intensity > 0 && speed < .6 && _filtered < 1.5) return intensity;
    if (deceleration <= activation) {
      _brakingSince ??= previous;
      if (time.difference(_brakingSince!) >= minimumBraking) {
        intensity = ((-deceleration - .6) / 3).clamp(.24, 1.0).toDouble();
      }
    } else if (deceleration > release) {
      _brakingSince = null;
      intensity = 0;
    } else if (intensity == 0) {
      _brakingSince = null;
    }
    return intensity;
  }
}
