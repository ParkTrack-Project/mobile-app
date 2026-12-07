import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/localization/app_localizations.dart';
import '../../../../core/services/location_warning_policy.dart';

class WifiLocationHint extends ConsumerStatefulWidget {
  const WifiLocationHint({
    super.key,
    required this.visible,
    this.checkWifi = true,
    required this.hasUsableFix,
    required this.locating,
    required this.suspicious,
    required this.networkDegraded,
    required this.networkProviderAvailable,
    this.accuracy,
    this.servicesDisabled,
    this.openSettings,
  });

  final bool visible;
  final bool checkWifi;
  final bool hasUsableFix;
  final bool locating;
  final bool suspicious;
  final bool networkDegraded;
  final bool? Function() networkProviderAvailable;
  final double? accuracy;
  final bool? servicesDisabled;
  final VoidCallback? openSettings;

  @override
  ConsumerState<WifiLocationHint> createState() => _WifiLocationHintState();
}

class _WifiLocationHintState extends ConsumerState<WifiLocationHint>
    with WidgetsBindingObserver {
  static const _location = MethodChannel('com.parktrack.mobile/location');
  final _policy = LocationWarningPolicy();
  Timer? _poll;
  Timer? _policyClock;
  Map<String, bool?>? _wifi;
  LocationWarning? _warning;
  bool _checking = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _warning = _evaluate();
    _policyClock = Timer.periodic(const Duration(seconds: 1), (_) => _update());
    if (widget.checkWifi) {
      unawaited(_refresh());
      _poll = Timer.periodic(const Duration(seconds: 10), (_) => _refresh());
    }
  }

  LocationWarning? _evaluate() => _policy.update(
    DateTime.now(),
    hasUsableFix: widget.hasUsableFix,
    locating: widget.locating,
    suspicious: widget.suspicious,
    networkDegraded: widget.networkDegraded,
    wifiEnabled: _wifi?['enabled'],
    accuracy: widget.accuracy,
    servicesDisabled: widget.servicesDisabled,
  );

  void _update() {
    final warning = _evaluate();
    if (warning != _warning) setState(() => _warning = warning);
  }

  @override
  void didUpdateWidget(covariant WifiLocationHint oldWidget) {
    super.didUpdateWidget(oldWidget);
    _warning = _evaluate();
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
    Map<String, bool?>? wifi;
    try {
      if (widget.checkWifi) {
        wifi = await _location.invokeMapMethod<String, bool?>('getWifiStatus');
      }
    } on PlatformException {
      // Wi-Fi state is optional.
    } on MissingPluginException {
      // The native settings bridge is only supported on Android.
    } finally {
      _checking = false;
    }
    if (!mounted) return;
    _wifi = wifi;
    _update();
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
    _policyClock?.cancel();
    _poll?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final warning = _warning;
    if (!widget.visible || warning == null) return const SizedBox.shrink();
    final s = ref.watch(l10nProvider);
    final theme = Theme.of(context);
    final showWifi = warning == LocationWarning.wifiDisabled;
    final text = switch (warning) {
      LocationWarning.lowAccuracy => s.lowLocationAccuracy,
      LocationWarning.networkDegraded =>
        widget.networkProviderAvailable() == false
            ? s.networkPositionUnavailable
            : s.networkPositionDegraded,
      LocationWarning.wifiDisabled => s.wifiLocationHint,
      LocationWarning.locationLost => s.temporaryLocationUnavailable,
      LocationWarning.suspicious => s.unreliablePosition,
      LocationWarning.permissionDenied => s.locationPermissionDenied,
      LocationWarning.servicesDisabled => s.locationServicesDisabled,
    };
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
              showWifi ? Icons.wifi_off_rounded : Icons.location_searching,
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
              onPressed: () {
                _policy.dismiss(warning, DateTime.now());
                _update();
              },
              tooltip: MaterialLocalizations.of(context).closeButtonTooltip,
              icon: const Icon(Icons.close, size: 18),
            ),
          ],
        ),
      ),
    );
  }
}
