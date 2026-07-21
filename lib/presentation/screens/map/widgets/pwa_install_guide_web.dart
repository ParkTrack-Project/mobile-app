import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:web/web.dart' as web;
import '../../../../core/localization/app_localizations.dart';

class PwaInstallGuide extends ConsumerStatefulWidget {
  const PwaInstallGuide({super.key});

  @override
  ConsumerState<PwaInstallGuide> createState() => _PwaInstallGuideState();
}

class _PwaInstallGuideState extends ConsumerState<PwaInstallGuide> {
  bool _isVisible = false;
  static const _storageKey = 'parktrack_pwa_dismissed_v1';

  @override
  void initState() {
    super.initState();
    if (kIsWeb) {
      _checkEligibility();
    }
  }

  void _checkEligibility() {
    final userAgent = web.window.navigator.userAgent.toLowerCase();
    final isIos = userAgent.contains('iphone') || userAgent.contains('ipad');
    if (!isIos) return;

    // Check if already in standalone mode
    final isStandalone = web.window.matchMedia('(display-mode: standalone)').matches;
    if (isStandalone) return;

    // Check if dismissed before
    final dismissed = web.window.localStorage.getItem(_storageKey);
    if (dismissed != null) return;

    setState(() => _isVisible = true);
  }

  void _dismiss() {
    web.window.localStorage.setItem(_storageKey, 'true');
    setState(() => _isVisible = false);
  }

  @override
  Widget build(BuildContext context) {
    if (!_isVisible) return const SizedBox.shrink();

    final s = ref.watch(l10nProvider);

    return Positioned(
      bottom: 100,
      left: 16,
      right: 16,
      child: Material(
        elevation: 8,
        borderRadius: BorderRadius.circular(16),
        child: Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: Theme.of(context).colorScheme.surface,
            borderRadius: BorderRadius.circular(16),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  const Icon(Icons.install_mobile, color: Colors.blue),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      s.installPwa,
                      style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16),
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.close, size: 20),
                    onPressed: _dismiss,
                  ),
                ],
              ),
              const SizedBox(height: 12),
              _buildStep(
                icon: Icons.ios_share,
                text: s.pwaStep1,
              ),
              const SizedBox(height: 8),
              _buildStep(
                icon: Icons.add_box_outlined,
                text: s.pwaStep2,
              ),
              const SizedBox(height: 16),
              SizedBox(
                width: double.infinity,
                child: FilledButton(
                  onPressed: _dismiss,
                  child: Text(s.close),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildStep({required IconData icon, required String text}) {
    return Row(
      children: [
        Icon(icon, size: 20, color: Theme.of(context).hintColor),
        const SizedBox(width: 12),
        Expanded(
          child: Text(
            text,
            style: const TextStyle(fontSize: 14),
          ),
        ),
      ],
    );
  }
}
