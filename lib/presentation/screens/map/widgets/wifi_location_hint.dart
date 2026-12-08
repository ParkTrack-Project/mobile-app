import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:geolocator/geolocator.dart';

import '../../../../core/localization/app_localizations.dart';
import '../../../../core/services/location_warning_policy.dart';
import '../../../../core/services/navigation_trace.dart';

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
    if (warning != _warning) {
      final previous = _warning;
      setState(() => _warning = warning);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || NavigationTrace.sink == null) return;
        final strings = ref.read(l10nProvider);
        String text(LocationWarning value) => switch (value) {
          LocationWarning.wifiDisabled => strings.wifiLocationHint,
          LocationWarning.lowAccuracy ||
          LocationWarning.networkDegraded => strings.preciseLocationRecommended,
          LocationWarning.locationLost => strings.degradedPosition,
          LocationWarning.suspicious => strings.unreliablePosition,
          LocationWarning.permissionDenied => strings.locationPermissionDenied,
          LocationWarning.servicesDisabled => strings.locationServicesDisabled,
        };
        if (previous != null) {
          NavigationTrace.sink?.call('user_message', {
            'id': 'location_warning.${previous.name}',
            'phase': 'dismissed',
            'text': text(previous),
            'type': 'banner',
            'severity': previous == LocationWarning.suspicious
                ? 'warning'
                : 'info',
            'automatic': true,
          }, false);
        }
        if (warning != null) {
          NavigationTrace.sink?.call('user_message', {
            'id': 'location_warning.${warning.name}',
            'phase': 'shown',
            'text': text(warning),
            'type': 'banner',
            'severity': warning == LocationWarning.suspicious
                ? 'warning'
                : 'info',
            'trigger': 'location_warning_policy',
            'automatic': true,
            'actions': [
              if (warning == LocationWarning.wifiDisabled) 'settings',
            ],
          }, false);
        }
      });
    }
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
    NavigationTrace.sink?.call('location_settings', {
      'wifiEnabled': wifi?['enabled'],
      'wifiConnected': wifi?['connected'],
      'precise': wifi?['precise'],
    }, false);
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
    if (warning == LocationWarning.locationLost ||
        (warning == LocationWarning.suspicious && !widget.hasUsableFix)) {
      return Tooltip(
        message: s.degradedPosition,
        child: Material(
          shape: const CircleBorder(),
          color: theme.colorScheme.surfaceContainerHigh,
          child: const Padding(
            padding: EdgeInsets.all(8),
            child: Icon(Icons.location_disabled, size: 18),
          ),
        ),
      );
    }
    if (warning == LocationWarning.suspicious) return const SizedBox.shrink();
    final showPrecise =
        (warning == LocationWarning.lowAccuracy ||
            warning == LocationWarning.networkDegraded) &&
        _wifi?['precise'] == false;
    if (!showPrecise &&
        (warning == LocationWarning.lowAccuracy ||
            warning == LocationWarning.networkDegraded)) {
      return const SizedBox.shrink();
    }
    final text = switch (warning) {
      LocationWarning.lowAccuracy ||
      LocationWarning.networkDegraded => s.preciseLocationRecommended,
      LocationWarning.wifiDisabled => s.wifiLocationHint,
      LocationWarning.locationLost => s.degradedPosition,
      LocationWarning.suspicious => s.unreliablePosition,
      LocationWarning.permissionDenied => s.locationPermissionDenied,
      LocationWarning.servicesDisabled => s.locationServicesDisabled,
    };
    final openSettings = showWifi
        ? _openWifiSettings
        : showPrecise
        ? Geolocator.openAppSettings
        : widget.openSettings;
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
                NavigationTrace.sink?.call('interaction', {
                  'id': 'warning_dismissed',
                  'screen': 'map',
                  'action': 'dismiss_warning',
                  'value': warning.name,
                }, false);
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
