import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../providers/settings_provider.dart';

class LanguageSwitcher extends ConsumerWidget {
  const LanguageSwitcher({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(settingsProvider);
    final locale = settings.locale ?? const Locale('ru');
    final isEn = locale.languageCode == 'en';

    return SegmentedButton<String>(
      segments: const [
        ButtonSegment(value: 'ru', label: Text('RU')),
        ButtonSegment(value: 'en', label: Text('EN')),
      ],
      selected: {isEn ? 'en' : 'ru'},
      onSelectionChanged: (values) {
        ref.read(settingsProvider.notifier).setLanguage(values.first);
      },
      style: const ButtonStyle(
        visualDensity: VisualDensity.compact,
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      ),
    );
  }
}
