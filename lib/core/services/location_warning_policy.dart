enum LocationWarning {
  lowAccuracy,
  networkDegraded,
  wifiDisabled,
  locationLost,
  suspicious,
  permissionDenied,
  servicesDisabled,
}

/// Presentation policy for accepted fixes. Provider arbitration is independent.
class LocationWarningPolicy {
  LocationWarningPolicy({
    this.startupGrace = const Duration(seconds: 18),
    this.accuracyGrace = const Duration(seconds: 25),
    this.networkGrace = const Duration(seconds: 30),
    this.recoveryGrace = const Duration(seconds: 8),
    this.cooldown = const Duration(minutes: 5),
  });

  final Duration startupGrace;
  final Duration accuracyGrace;
  final Duration networkGrace;
  final Duration recoveryGrace;
  final Duration cooldown;
  final _dismissedUntil = <LocationWarning, DateTime>{};
  DateTime? _startedAt;
  DateTime? _changedAt;
  LocationWarning? _condition;
  LocationWarning? _warning;
  bool _coarse = false;

  LocationWarning? update(
    DateTime now, {
    required bool hasUsableFix,
    required bool locating,
    required bool suspicious,
    required bool networkDegraded,
    required bool? wifiEnabled,
    bool? precise,
    required double? accuracy,
    required bool? servicesDisabled,
  }) {
    final startedAt = _startedAt ??= now;
    if (_warning == LocationWarning.wifiDisabled && wifiEnabled == true) {
      _warning = null;
    }
    if ((_warning == LocationWarning.lowAccuracy ||
            _warning == LocationWarning.networkDegraded) &&
        precise == true) {
      _warning = null;
    }
    _coarse = hasUsableFix && (accuracy ?? 0) > (_coarse ? 40 : 60);
    final condition = switch (servicesDisabled) {
      true => LocationWarning.servicesDisabled,
      false => LocationWarning.permissionDenied,
      null
          when wifiEnabled == false &&
              (suspicious || networkDegraded || _coarse || !hasUsableFix) =>
        LocationWarning.wifiDisabled,
      null when precise == false && (networkDegraded || _coarse || locating) =>
        LocationWarning.lowAccuracy,
      null when suspicious && (locating || !hasUsableFix) =>
        LocationWarning.suspicious,
      null when !hasUsableFix && now.difference(startedAt) >= startupGrace =>
        LocationWarning.locationLost,
      null when precise == null && locating && _coarse && networkDegraded =>
        wifiEnabled == false
            ? LocationWarning.wifiDisabled
            : LocationWarning.networkDegraded,
      null when precise == null && locating && _coarse =>
        LocationWarning.lowAccuracy,
      _ => null,
    };
    if (condition != _condition) {
      _condition = condition;
      _changedAt = now;
    }
    final elapsed = now.difference(_changedAt ?? now);
    final threshold = switch (condition) {
      LocationWarning.lowAccuracy => accuracyGrace,
      LocationWarning.networkDegraded => networkGrace,
      LocationWarning.wifiDisabled when suspicious || !hasUsableFix =>
        Duration.zero,
      LocationWarning.wifiDisabled => const Duration(seconds: 5),
      _ => Duration.zero,
    };
    if (condition == null) {
      if (elapsed >= recoveryGrace) _warning = null;
    } else if (elapsed >= threshold) {
      _warning = condition;
    } else if (_warning != condition && elapsed >= recoveryGrace) {
      _warning = null;
    }
    if (_warning case final warning?) {
      final until = _dismissedUntil[warning];
      if (until == null || !now.isBefore(until)) return warning;
    }
    return null;
  }

  void dismiss(LocationWarning warning, DateTime now) {
    _dismissedUntil[warning] = now.add(cooldown);
  }
}
