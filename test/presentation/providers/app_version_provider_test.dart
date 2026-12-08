import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile/core/storage/settings_storage.dart';
import 'package:mobile/presentation/providers/app_version_provider.dart';
import 'package:mobile/presentation/providers/settings_provider.dart';
import 'package:mobile/presentation/screens/profile/profile_screen.dart';
import 'package:mobile/presentation/screens/profile/navigation_diagnostics_screen.dart';
import 'package:package_info_plus/package_info_plus.dart';

class _TestSettingsStorage extends SettingsStorage {
  @override
  Future<ThemeMode> getThemeMode() async => ThemeMode.system;

  @override
  Future<String?> getLanguage() async => 'ru';
}

void main() {
  test(
    'reads and formats the application version from package metadata',
    () async {
      PackageInfo.setMockInitialValues(
        appName: 'ParkTrack',
        packageName: 'com.parktrack.mobile',
        version: '1.5.0',
        buildNumber: '8',
        buildSignature: '',
      );
      final container = ProviderContainer();
      addTearDown(container.dispose);

      final appVersion = await container.read(appVersionProvider.future);

      expect(appVersion.version, '1.5.0');
      expect(appVersion.buildNumber, '8');
      expect(appVersion.label, 'ParkTrack v1.5.0+8');
    },
  );

  testWidgets('shows the version supplied by appVersionProvider', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(800, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          settingsStorageProvider.overrideWithValue(_TestSettingsStorage()),
          appVersionProvider.overrideWith(
            (ref) async =>
                const AppVersion(version: '9.8.7', buildNumber: '654'),
          ),
        ],
        child: const MaterialApp(home: ProfileScreen()),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('ParkTrack v9.8.7+654'), findsOneWidget);
    expect(find.text('ParkTrack v1.3.0+3'), findsNothing);
  });

  testWidgets('opens diagnostics only after a complete version hold', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(800, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          settingsStorageProvider.overrideWithValue(_TestSettingsStorage()),
          appVersionProvider.overrideWith(
            (ref) async =>
                const AppVersion(version: '9.8.7', buildNumber: '654'),
          ),
        ],
        child: const MaterialApp(home: ProfileScreen()),
      ),
    );
    await tester.pumpAndSettle();
    final version = find.text('ParkTrack v9.8.7+654');
    expect(find.byType(NavigationDiagnosticsScreen), findsNothing);

    final early = await tester.startGesture(tester.getCenter(version));
    await tester.pump(const Duration(seconds: 2));
    await early.up();
    await tester.pumpAndSettle();
    expect(find.byType(NavigationDiagnosticsScreen), findsNothing);

    final hold = await tester.startGesture(tester.getCenter(version));
    await tester.pump(const Duration(milliseconds: 3100));
    await tester.pump(const Duration(milliseconds: 400));
    await hold.up();
    expect(find.byType(NavigationDiagnosticsScreen), findsOneWidget);
  });
}
