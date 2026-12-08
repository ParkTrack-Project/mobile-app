import 'package:flutter/material.dart';

import '../../../../core/utils/navigation_deeplink.dart';

Future<void> showExternalNavigationAlert(
  BuildContext context,
  Object error,
  String genericMessage,
) async {
  final ru = Localizations.localeOf(context).languageCode == 'ru';
  final message = switch (error) {
    YandexLaunchException(
      failure: ExternalLaunchFailure.missing,
      target: YandexTarget.navigator,
    ) =>
      ru
          ? 'Яндекс Навигатор не установлен'
          : 'Yandex Navigator is not installed',
    YandexLaunchException(failure: ExternalLaunchFailure.missing) =>
      ru ? 'Яндекс Карты не установлены' : 'Yandex Maps is not installed',
    YandexLaunchException(failure: ExternalLaunchFailure.unsupported) =>
      ru
          ? 'Приложение не поддерживает эту ссылку'
          : 'The app cannot open this link',
    _ => genericMessage,
  };
  await showDialog<void>(
    context: context,
    builder: (context) => AlertDialog(
      icon: const Icon(Icons.navigation_outlined),
      title: Text(message),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(MaterialLocalizations.of(context).okButtonLabel),
        ),
      ],
    ),
  );
}
