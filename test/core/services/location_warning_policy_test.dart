import 'package:flutter_test/flutter_test.dart';
import 'package:mobile/core/services/location_warning_policy.dart';

void main() {
  final epoch = DateTime.utc(2026, 12, 7);
  late LocationWarningPolicy policy;
  setUp(() => policy = LocationWarningPolicy());

  LocationWarning? sample(
    int seconds, {
    bool usable = true,
    bool locating = true,
    bool suspicious = false,
    bool degraded = false,
    bool? wifiEnabled = true,
    bool? precise,
    double accuracy = 20,
    bool? servicesDisabled,
  }) => policy.update(
    epoch.add(Duration(seconds: seconds)),
    hasUsableFix: usable,
    locating: locating,
    suspicious: suspicious,
    networkDegraded: degraded,
    wifiEnabled: wifiEnabled,
    precise: precise,
    accuracy: accuracy,
    servicesDisabled: servicesDisabled,
  );

  test('provider fallback remains silent with a usable accurate fix', () {
    expect(sample(0, degraded: true), isNull);
    expect(sample(17, degraded: true), isNull);
    expect(sample(60, degraded: true), isNull);
  });

  test('coarse navigation fix uses persistence and accuracy hysteresis', () {
    expect(sample(0, accuracy: 61), isNull);
    expect(sample(20, accuracy: 51), isNull);
    expect(sample(25, accuracy: 58), LocationWarning.lowAccuracy);
    expect(sample(26, accuracy: 37), LocationWarning.lowAccuracy);
    expect(sample(31, accuracy: 70), LocationWarning.lowAccuracy);
    expect(sample(35, accuracy: 37), LocationWarning.lowAccuracy);
    expect(sample(43, accuracy: 37), isNull);
  });

  test('only an explicitly disabled adapter gets the Wi-Fi recommendation', () {
    expect(sample(0, accuracy: 120, degraded: true), isNull);
    expect(
      sample(30, accuracy: 120, degraded: true),
      LocationWarning.networkDegraded,
    );
    expect(
      sample(31, accuracy: 120, degraded: true, wifiEnabled: false),
      LocationWarning.networkDegraded,
    );
    expect(
      sample(61, accuracy: 120, degraded: true, wifiEnabled: false),
      LocationWarning.wifiDisabled,
    );
    expect(sample(62, accuracy: 120, degraded: true, precise: true), isNull);
  });

  test('recommends Wi-Fi early in map browsing and respects dismissal', () {
    expect(
      sample(0, locating: false, wifiEnabled: false, degraded: true),
      isNull,
    );
    expect(
      sample(5, locating: false, wifiEnabled: false, degraded: true),
      LocationWarning.wifiDisabled,
    );
    policy.dismiss(
      LocationWarning.wifiDisabled,
      epoch.add(const Duration(seconds: 5)),
    );
    expect(
      sample(6, locating: false, wifiEnabled: false, suspicious: true),
      isNull,
    );
    expect(
      sample(305, locating: false, wifiEnabled: false, suspicious: true),
      LocationWarning.wifiDisabled,
    );
    expect(
      sample(306, locating: false, wifiEnabled: true, precise: true),
      isNull,
    );
  });

  test('only a measured restriction triggers precise permission advice', () {
    expect(sample(0, accuracy: 100, degraded: true, precise: true), isNull);
    expect(sample(60, accuracy: 100, degraded: true, precise: true), isNull);
    expect(sample(61, accuracy: 100, precise: false), isNull);
    expect(
      sample(86, accuracy: 100, precise: false),
      LocationWarning.lowAccuracy,
    );
  });

  test(
    'losing a usable fix and suspicious jumps take priority immediately',
    () {
      expect(sample(0, locating: false, usable: false), isNull);
      expect(sample(17, locating: false, usable: false), isNull);
      expect(
        sample(18, locating: false, usable: false),
        LocationWarning.locationLost,
      );
      expect(sample(19), LocationWarning.locationLost);
      expect(sample(27), isNull);
      expect(sample(28, suspicious: true), LocationWarning.suspicious);
      expect(
        sample(29, servicesDisabled: false),
        LocationWarning.permissionDenied,
      );
    },
  );

  test(
    'dismissal survives fluctuation and permits a different urgent warning',
    () {
      sample(0, accuracy: 140);
      expect(sample(25, accuracy: 140), LocationWarning.lowAccuracy);
      policy.dismiss(
        LocationWarning.lowAccuracy,
        epoch.add(const Duration(seconds: 25)),
      );
      expect(sample(26, accuracy: 20), isNull);
      expect(sample(35, accuracy: 140), isNull);
      expect(sample(65, accuracy: 140), isNull);
      expect(sample(66, usable: false), LocationWarning.locationLost);
      expect(
        sample(67, usable: false, suspicious: true),
        LocationWarning.suspicious,
      );
      expect(sample(90, accuracy: 140), LocationWarning.suspicious);
      expect(sample(115, accuracy: 140), isNull);
      expect(sample(325, accuracy: 140), LocationWarning.lowAccuracy);
    },
  );
}
