import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/localization/app_localizations.dart';

class WifiLocationHint extends ConsumerStatefulWidget {
  const WifiLocationHint({
    super.key,
    required this.visible,
    this.checkWifi = true,
    this.status,
    this.preferWifi = false,
    this.openSettings,
    this.statusIcon = Icons.location_searching,
    this.stale = false,
    this.cooldown = const Duration(minutes: 3),
  });

  final bool visible;
  final bool checkWifi;
  final String? status;
  final bool preferWifi;
  final VoidCallback? openSettings;
  final IconData statusIcon;
  final bool stale;
  final Duration cooldown;

  @override
  ConsumerState<WifiLocationHint> createState() => _WifiLocationHintState();
}

class _WifiLocationHintState extends ConsumerState<WifiLocationHint>
    with WidgetsBindingObserver {
  static const _location = MethodChannel('com.parktrack.mobile/location');
  final _dismissed = <String, DateTime>{};
  Timer? _initialCheck;
  Timer? _poll;
  bool _wifiDisabled = false;
  bool _showStale = false;
  bool _checking = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _initialCheck = Timer(const Duration(seconds: 12), () {
      setState(() => _showStale = true);
      unawaited(_refresh());
      _poll = Timer.periodic(const Duration(seconds: 10), (_) => _refresh());
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) unawaited(_refresh());
  }

  Future<void> _refresh() async {
    if (_checking ||
        !widget.visible ||
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.paused) {
      return;
    }
    _checking = true;
    var disabled = false;
    try {
      if (widget.checkWifi) {
        disabled = await _location.invokeMethod<bool>('isWifiEnabled') == false;
      }
    } on PlatformException {
      // Wi-Fi state is optional.
    } on MissingPluginException {
      // The native settings bridge is only supported on Android.
    } finally {
      _checking = false;
    }
    if (!mounted) return;
    final now = DateTime.now();
    if (disabled != _wifiDisabled ||
        _dismissed.values.any((time) => !now.isBefore(time))) {
      setState(() {
        _wifiDisabled = disabled;
        _dismissed.removeWhere((_, time) => !now.isBefore(time));
      });
    }
  }

  Future<void> _openWifiSettings() async {
    try {
      await _location.invokeMethod<void>('openWifiSettings');
    } on PlatformException {
      return;
    } on MissingPluginException {
      return;
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _initialCheck?.cancel();
    _poll?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.visible) return const SizedBox.shrink();
    final s = ref.watch(l10nProvider);
    final theme = Theme.of(context);
    final showWifi =
        _wifiDisabled && (widget.status == null || widget.preferWifi);
    final text = showWifi
        ? s.wifiLocationHint
        : widget.status ??
              (widget.stale && _showStale
                  ? s.temporaryLocationUnavailable
                  : null);
    if (text == null || _dismissed.containsKey(text)) {
      return const SizedBox.shrink();
    }
    final openSettings = showWifi ? _openWifiSettings : widget.openSettings;
    return Material(
      color: theme.colorScheme.surfaceContainerHigh,
      borderRadius: BorderRadius.circular(12),
      elevation: 2,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 260),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(width: 10),
            Icon(
              showWifi ? Icons.wifi_off_rounded : widget.statusIcon,
              size: 18,
            ),
            const SizedBox(width: 8),
            Flexible(child: Text(text, style: theme.textTheme.bodySmall)),
            if (openSettings != null)
              IconButton(
                onPressed: openSettings,
                tooltip: showWifi ? s.enableWifi : s.settings,
                icon: const Icon(Icons.settings_outlined, size: 18),
              ),
            IconButton(
              onPressed: () => setState(() {
                _dismissed[text] = DateTime.now().add(widget.cooldown);
              }),
              tooltip: MaterialLocalizations.of(context).closeButtonTooltip,
              icon: const Icon(Icons.close, size: 18),
            ),
          ],
        ),
      ),
    );
  }
}
