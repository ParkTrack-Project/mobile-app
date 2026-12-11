import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

class DiagnosticStorage {
  DiagnosticStorage({Directory? directory}) : _directory = directory;

  static const sessionLimit = 12 * 1024 * 1024;
  static const maxTrips = 6;

  final Directory? _directory;
  late final Future<Directory> _root = _directory == null
      ? getApplicationSupportDirectory().then(
          (parent) =>
              Directory('${parent.path}/navigation-diagnostics').create(),
        )
      : _directory.create(recursive: true);
  static const platform = MethodChannel('com.parktrack.mobile/diagnostics');

  Future<File> _file(String id, String name) async =>
      File('${(await _root).path}/$id/$name');

  Future<List<String>> trips() async => (await (await _root).list().toList())
      .whereType<Directory>()
      .map((item) => item.path.split(Platform.pathSeparator).last)
      .where((id) => RegExp(r'^\d+$').hasMatch(id))
      .toList();

  Future<void> put(String id, String name, String data) async {
    final file = await _file(id, name);
    await file.parent.create();
    final temporary = await File(
      '${file.path}.tmp',
    ).writeAsString(data, flush: true);
    await temporary.rename(file.path);
  }

  Future<void> append(String id, String data) async => (await _file(
    id,
    'events.jsonl',
  )).writeAsString(data, mode: FileMode.append, flush: true);

  Future<String?> read(String id, String name) async {
    final file = await _file(id, name);
    return await file.exists()
        ? utf8.decode(await file.readAsBytes(), allowMalformed: true)
        : null;
  }

  Future<int> eventSize(String id) async {
    final file = await _file(id, 'events.jsonl');
    return await file.exists() ? file.length() : 0;
  }

  Future<void> remove(String id) async =>
      (await _file(id, 'events.jsonl')).parent.delete(recursive: true);

  Future<Map<String, Object?>> environment() async => {
    'platform': Platform.operatingSystem,
    'osVersion': Platform.operatingSystemVersion,
    if (Platform.isAndroid)
      ...await platform.invokeMapMethod<String, Object?>('environment') ??
          const {},
  };

  Future<bool> save(String name, Uint8List bytes) async {
    if (Platform.isAndroid) {
      return await platform.invokeMethod<bool>('save', {
            'name': name,
            'bytes': bytes,
          }) ??
          false;
    }
    return false;
  }
}
