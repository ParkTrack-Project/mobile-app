import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/localization/app_localizations.dart';

class WifiLocationHint extends ConsumerStatefulWidget {
  const WifiLocationHint({super.key, required this.visible});

  final bool visible;

  @override
  ConsumerState<WifiLocationHint> createState() => _WifiLocationHintState();
}

class _WifiLocationHintState extends ConsumerState<WifiLocationHint>
    with WidgetsBindingObserver {
  static const _location = MethodChannel('com.parktrack.mobile/location');
  static const _reminderInterval = Duration(minutes: 3);

  Timer? _initialCheck;
  Timer? _reminder;
  Timer? _dismiss;
  DateTime? _lastPrompt;
  bool _show = false;
  bool _checking = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _initialCheck = Timer(const Duration(seconds: 12), () {
      unawaited(_check());
      _reminder = Timer.periodic(_reminderInterval, (_) => _check());
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && _lastPrompt != null) {
      unawaited(_check());
    }
  }

  Future<void> _check() async {
    if (_checking ||
        !widget.visible ||
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.paused) {
      return;
    }
    _checking = true;
    try {
      final enabled = await _location.invokeMethod<bool>('isWifiEnabled');
      if (!mounted) return;
      if (enabled != false) {
        _hide();
        return;
      }
      final now = DateTime.now();
      final lastPrompt = _lastPrompt;
      if (lastPrompt != null &&
          now.difference(lastPrompt) < _reminderInterval) {
        return;
      }
      _lastPrompt = now;
      setState(() => _show = true);
      _dismiss?.cancel();
      _dismiss = Timer(const Duration(seconds: 9), _hide);
    } on PlatformException {
      _hide();
    } on MissingPluginException {
      _hide();
    } finally {
      _checking = false;
    }
  }

  void _hide() {
    if (mounted && _show) setState(() => _show = false);
  }

  Future<void> _openWifiSettings() async {
    _hide();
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
    _reminder?.cancel();
    _dismiss?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!_show || !widget.visible) return const SizedBox.shrink();
    final s = ref.watch(l10nProvider);
    return Tooltip(
      message: s.wifiLocationHint,
      child: ActionChip(
        avatar: const Icon(Icons.wifi_off_rounded, size: 16),
        label: Text(s.enableWifi),
        onPressed: _openWifiSettings,
      ),
    );
  }
}
