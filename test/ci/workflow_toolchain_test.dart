import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('all Flutter workflows and actions use the tested SDK version', () {
    const expectedFlutterVersion = '3.41.7';
    final definitionFiles =
        [
          ...Directory('.github/workflows').listSync(),
          ...Directory('.github/actions').listSync(recursive: true),
        ].whereType<File>().where(
          (file) => file.path.endsWith('.yml') || file.path.endsWith('.yaml'),
        );

    final flutterDefinitions = <File>[];
    for (final file in definitionFiles) {
      final definition = file.readAsStringSync();
      if (!definition.contains('subosito/flutter-action@')) {
        continue;
      }

      flutterDefinitions.add(file);
      final version = RegExp(
        r'''flutter-version:\s*['"]?([^'"\s#]+)''',
      ).firstMatch(definition)?.group(1);

      expect(
        version,
        expectedFlutterVersion,
        reason:
            '${file.path} must pin the Flutter version so a new '
            'stable Dart SDK cannot break the locked code-generation tools.',
      );
    }

    expect(
      flutterDefinitions,
      isNotEmpty,
      reason: 'At least one Flutter workflow or action must be checked.',
    );
  });
}
