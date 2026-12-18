import 'dart:async';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';
import 'package:pointer_interceptor/pointer_interceptor.dart';
import 'package:url_launcher/url_launcher.dart';
import '../../providers/app_version_provider.dart';
import '../../providers/auth_provider.dart';
import '../../providers/settings_provider.dart';
import '../../providers/voice_guidance.dart';
import '../../providers/navigation_voices.dart';
import '../../../core/localization/app_localizations.dart';
import '../../../core/utils/map_traffic_support.dart';
import 'navigation_diagnostics_screen.dart';
import '../../widgets/content_skeleton.dart';

class ProfileScreen extends ConsumerWidget {
  const ProfileScreen({super.key});

  Future<void> _launchUrl(String url) async {
    final uri = Uri.parse(url);
    if (!await launchUrl(uri, mode: LaunchMode.externalApplication)) {
      throw Exception('Could not launch $url');
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(l10nProvider);
    final authState = ref.watch(authStateProvider);
    final settings = ref.watch(settingsProvider);
    final appVersion = ref.watch(appVersionProvider);

    final user = authState.maybeWhen(
      authenticated: (u) => u,
      orElse: () => null,
    );

    return PointerInterceptor(
      intercepting: kIsWeb,
      child: AnnotatedRegion<SystemUiOverlayStyle>(
        value: const SystemUiOverlayStyle(
          systemNavigationBarColor: Colors.black,
          systemNavigationBarIconBrightness: Brightness.light,
          systemNavigationBarContrastEnforced: true,
        ),
        child: Scaffold(
          appBar: AppBar(title: Text(s.settings)),
          body: SafeArea(
            top: false,
            bottom: true,
            child: ListView(
              padding: const EdgeInsets.symmetric(vertical: 16),
              children: [
                // --- Account Section ---
                _buildSectionHeader(s.account),
                if (authState.maybeWhen(
                  loading: () => true,
                  orElse: () => false,
                ))
                  const ListTile(
                    leading: SkeletonBlock(width: 40, height: 40),
                    title: Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: SkeletonBlock(width: 132, height: 14),
                    ),
                    subtitle: Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: SkeletonBlock(width: 172, height: 11),
                    ),
                  )
                else if (user != null)
                  ListTile(
                    leading: const CircleAvatar(child: Icon(Icons.person)),
                    title: Text(user.fullName ?? user.email),
                    subtitle: Text(user.email),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () => GoRouter.of(context).push('/profile/edit'),
                  )
                else
                  ListTile(
                    leading: const CircleAvatar(
                      child: Icon(Icons.person_outline),
                    ),
                    title: Text(s.notAuthenticated),
                  ),

                const Divider(),

                _buildSectionHeader(s.generalSettings),
                ListTile(
                  leading: const Icon(Icons.navigation_outlined),
                  title: Text(s.navigationSettings),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => const NavigationSettingsPage(),
                    ),
                  ),
                ),

                const Divider(),

                // --- Appearance Section ---
                _buildSectionHeader(s.appearance),
                ListTile(
                  leading: const Icon(Icons.palette_outlined),
                  title: Text(s.theme),
                  subtitle: Text(_themeModeName(settings.themeMode, s)),
                  onTap: () => _showThemePicker(context, ref, s),
                ),

                const Divider(),

                // --- Language Section ---
                _buildSectionHeader(s.language),
                ListTile(
                  leading: const Icon(Icons.language_outlined),
                  title: Text(s.language),
                  subtitle: Text(
                    _languageName(settings.locale?.languageCode, s),
                  ),
                  onTap: () => _showLanguagePicker(context, ref, s),
                ),

                // --- Information Section ---
                _buildSectionHeader(s.info),
                ListTile(
                  leading: const Icon(Icons.privacy_tip_outlined),
                  title: Text(s.privacyPolicy),
                  onTap: () => _launchUrl('https://parktrack.app/privacy'),
                ),
                ListTile(
                  leading: const Icon(Icons.delete_outline),
                  title: Text(s.dataErasure),
                  onTap: () => _launchUrl('https://parktrack.app/data-erasure'),
                ),
                ListTile(
                  leading: const Icon(Icons.code_outlined),
                  title: Text(s.github),
                  onTap: () =>
                      _launchUrl('https://github.com/ParkTrack-Project'),
                ),

                const SizedBox(height: 32),

                if (user != null)
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 20),
                    child: OutlinedButton.icon(
                      onPressed: () => _showLogoutDialog(context, ref, s),
                      icon: const Icon(Icons.logout, color: Colors.red),
                      label: Text(
                        s.logout,
                        style: const TextStyle(color: Colors.red),
                      ),
                      style: OutlinedButton.styleFrom(
                        side: const BorderSide(color: Colors.red),
                        padding: const EdgeInsets.symmetric(vertical: 12),
                      ),
                    ),
                  ),

                const SizedBox(height: 24),
                appVersion.maybeWhen(
                  data: (version) => _VersionHoldLabel(
                    label: version.label,
                    onActivated: () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => const NavigationDiagnosticsScreen(),
                      ),
                    ),
                  ),
                  orElse: () => const SizedBox.shrink(),
                ),
                const SizedBox(height: 16),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildSectionHeader(String title) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
      child: Text(
        title.toUpperCase(),
        style: const TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.bold,
          color: Colors.grey,
          letterSpacing: 1.2,
        ),
      ),
    );
  }

  String _themeModeName(ThemeMode mode, AppStrings s) {
    switch (mode) {
      case ThemeMode.system:
        return s.themeSystem;
      case ThemeMode.light:
        return s.themeLight;
      case ThemeMode.dark:
        return s.themeDark;
    }
  }

  String _languageName(String? code, AppStrings s) {
    if (code == null) return s.langSystem;
    if (code == 'ru') return s.langRussian;
    if (code == 'en') return s.langEnglish;
    return code;
  }

  void _showThemePicker(BuildContext context, WidgetRef ref, AppStrings s) {
    final currentMode = ref.read(settingsProvider).themeMode;
    showModalBottomSheet(
      context: context,
      builder: (_) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.all(16.0),
              child: Text(
                s.selectTheme,
                style: const TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
            _buildPickerItem(
              context,
              ref,
              s.themeSystem,
              ThemeMode.system,
              currentMode == ThemeMode.system,
            ),
            _buildPickerItem(
              context,
              ref,
              s.themeLight,
              ThemeMode.light,
              currentMode == ThemeMode.light,
            ),
            _buildPickerItem(
              context,
              ref,
              s.themeDark,
              ThemeMode.dark,
              currentMode == ThemeMode.dark,
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }

  Widget _buildPickerItem(
    BuildContext context,
    WidgetRef ref,
    String title,
    ThemeMode mode,
    bool selected,
  ) {
    return ListTile(
      title: Text(title),
      trailing: selected ? const Icon(Icons.check, color: Colors.green) : null,
      onTap: () {
        ref.read(settingsProvider.notifier).setThemeMode(mode);
        Navigator.pop(context);
      },
    );
  }

  void _showLanguagePicker(BuildContext context, WidgetRef ref, AppStrings s) {
    final currentLang = ref.read(settingsProvider).locale?.languageCode;
    showModalBottomSheet(
      context: context,
      builder: (_) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.all(16.0),
              child: Text(
                s.selectLanguage,
                style: const TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
            _buildLangItem(
              context,
              ref,
              s.langSystem,
              null,
              currentLang == null,
              s,
            ),
            _buildLangItem(
              context,
              ref,
              s.langRussian,
              'ru',
              currentLang == 'ru',
              s,
            ),
            _buildLangItem(
              context,
              ref,
              s.langEnglish,
              'en',
              currentLang == 'en',
              s,
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }

  Widget _buildLangItem(
    BuildContext context,
    WidgetRef ref,
    String title,
    String? code,
    bool selected,
    AppStrings s,
  ) {
    return ListTile(
      title: Text(title),
      trailing: selected ? const Icon(Icons.check, color: Colors.green) : null,
      onTap: () {
        ref.read(settingsProvider.notifier).setLanguage(code);
        Navigator.pop(context);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(s.restartRequiredForMap),
            behavior: SnackBarBehavior.floating,
          ),
        );
      },
    );
  }

  void _showLogoutDialog(BuildContext context, WidgetRef ref, AppStrings s) {
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(s.logout),
        content: Text(s.logoutConfirm),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(s.cancel),
          ),
          TextButton(
            onPressed: () {
              Navigator.pop(context);
              ref.read(authStateProvider.notifier).signOut();
            },
            child: Text(s.logout, style: const TextStyle(color: Colors.red)),
          ),
        ],
      ),
    );
  }
}

class _VersionHoldLabel extends StatefulWidget {
  const _VersionHoldLabel({required this.label, required this.onActivated});

  final String label;
  final VoidCallback onActivated;

  @override
  State<_VersionHoldLabel> createState() => _VersionHoldLabelState();
}

class _VersionHoldLabelState extends State<_VersionHoldLabel> {
  static const _holdDuration = Duration(seconds: 3);
  static const _cancelDistance = 12.0;

  Timer? _timer;
  Offset? _downPosition;
  bool _pressed = false;

  void _start(PointerDownEvent event) {
    _timer?.cancel();
    _downPosition = event.position;
    setState(() => _pressed = true);
    _timer = Timer(_holdDuration, () {
      if (!mounted || !_pressed) return;
      HapticFeedback.mediumImpact();
      widget.onActivated();
      _cancel();
    });
  }

  void _move(PointerMoveEvent event) {
    final down = _downPosition;
    if (down != null && (event.position - down).distance > _cancelDistance) {
      _cancel();
    }
  }

  void _cancel([PointerEvent? _]) {
    _timer?.cancel();
    _timer = null;
    _downPosition = null;
    if (mounted && _pressed) setState(() => _pressed = false);
  }

  @override
  void dispose() {
    _cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Listener(
    onPointerDown: _start,
    onPointerMove: _move,
    onPointerUp: _cancel,
    onPointerCancel: _cancel,
    child: AnimatedContainer(
      duration: const Duration(milliseconds: 120),
      padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 16),
      decoration: BoxDecoration(
        color: _pressed
            ? Theme.of(context).colorScheme.primary.withValues(alpha: .08)
            : Colors.transparent,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Center(
        child: Text(
          widget.label,
          style: TextStyle(color: Colors.grey.shade500, fontSize: 12),
        ),
      ),
    ),
  );
}

class NavigationSettingsPage extends ConsumerWidget {
  const NavigationSettingsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(settingsProvider);
    final s = ref.watch(l10nProvider);
    final voices = ref.watch(voiceSelectionProvider);
    final russian = identical(s, AppStrings.ru);
    return PointerInterceptor(
      intercepting: kIsWeb,
      child: Scaffold(
        appBar: AppBar(title: Text(s.navigationSettings)),
        body: ListView(
          padding: const EdgeInsets.symmetric(vertical: 16),
          children: [
            SwitchListTile(
              secondary: const Icon(Icons.record_voice_over_outlined),
              title: Text(s.voiceGuidance),
              value: settings.voiceGuidance,
              onChanged: ref.read(settingsProvider.notifier).setVoiceGuidance,
            ),
            if (settings.voiceGuidance)
              ListTile(
                leading: const Icon(Icons.graphic_eq),
                title: Text(s.navigationVoice),
                subtitle: Text(voices.selected.label(russian)),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => showModalBottomSheet<void>(
                  context: context,
                  showDragHandle: true,
                  useSafeArea: true,
                  builder: (context) => PointerInterceptor(
                    intercepting: kIsWeb,
                    child: SafeArea(
                      child: ListView(
                        shrinkWrap: true,
                        children: [
                          ListTile(
                            title: Text(
                              s.navigationVoice,
                              style: Theme.of(context).textTheme.titleLarge,
                            ),
                          ),
                          for (final voice in voices.choices)
                            ListTile(
                              selected: voice == voices.selected,
                              leading: Icon(
                                voice == voices.selected
                                    ? Icons.check_circle
                                    : Icons.circle_outlined,
                              ),
                              title: Text(voice.label(russian)),
                              onTap: () {
                                ref
                                    .read(voiceSelectionProvider.notifier)
                                    .select(voice);
                                Navigator.pop(context);
                              },
                              trailing: IconButton(
                                icon: const Icon(Icons.play_circle_outline),
                                tooltip: s.previewVoice,
                                onPressed: () => ref
                                    .read(voiceGuidanceProvider)
                                    .preview(voice),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            SwitchListTile(
              secondary: const Icon(Icons.traffic_outlined),
              title: Text(s.trafficOnMap),
              subtitle: Text(
                mapTrafficSupported
                    ? s.trafficOnMapDescription
                    : s.trafficLayerUnavailable,
              ),
              value: mapTrafficSupported && settings.trafficLayerVisible,
              onChanged: mapTrafficSupported
                  ? ref.read(settingsProvider.notifier).setTrafficLayerVisible
                  : null,
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    s.navigationMarkerAppearance,
                    style: Theme.of(context).textTheme.titleSmall,
                  ),
                  const SizedBox(height: 8),
                  LayoutBuilder(
                    builder: (context, constraints) {
                      final stacked =
                          constraints.maxWidth <
                          300 * MediaQuery.textScalerOf(context).scale(1);
                      final width = stacked
                          ? constraints.maxWidth
                          : (constraints.maxWidth - 8) / 2;
                      return Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          for (final enabled in [true, false])
                            SizedBox(
                              width: width,
                              child: _MarkerOption(
                                enabled: enabled,
                                selected:
                                    enabled == settings.navigationMarkerLights,
                                label: enabled
                                    ? s.markerWithLights
                                    : s.markerWithoutLights,
                                onTap: () => ref
                                    .read(settingsProvider.notifier)
                                    .setNavigationMarkerLights(enabled),
                              ),
                            ),
                        ],
                      );
                    },
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _MarkerOption extends StatelessWidget {
  const _MarkerOption({
    required this.enabled,
    required this.selected,
    required this.label,
    required this.onTap,
  });

  final bool enabled;
  final bool selected;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Semantics(
      selected: selected,
      inMutuallyExclusiveGroup: true,
      child: Card.outlined(
        margin: EdgeInsets.zero,
        color: selected ? colors.primaryContainer : colors.surface,
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.all(8),
            child: Column(
              children: [
                Image.asset(
                  enabled
                      ? 'assets/navigation_marker_preview_lit.png'
                      : 'assets/navigation_marker_preview_unlit.png',
                  height: 80,
                  excludeFromSemantics: true,
                ),
                Row(
                  children: [
                    Icon(
                      selected
                          ? Icons.radio_button_checked
                          : Icons.radio_button_unchecked,
                      size: 20,
                      color: selected
                          ? colors.primary
                          : colors.onSurfaceVariant,
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(label, style: theme.textTheme.labelLarge),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
