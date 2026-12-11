import 'dart:convert';
import 'dart:js_interop';
import 'dart:typed_data';

import 'package:web/web.dart' as web;

class DiagnosticStorage {
  static const sessionLimit = 700 * 1024;
  static const maxTrips = 3;
  static const _prefix = 'parktrack:trip:';
  final _nextChunk = <String, int>{};

  String _key(String id, String name) => '$_prefix$id:$name';

  Iterable<String> get _keys sync* {
    final storage = web.window.localStorage;
    for (var index = 0; index < storage.length; index++) {
      final key = storage.key(index);
      if (key != null && key.startsWith(_prefix)) yield key;
    }
  }

  Future<List<String>> trips() async => _keys
      .where((key) => key.endsWith(':manifest.json'))
      .map((key) => key.split(':')[2])
      .toList();

  Future<void> put(String id, String name, String data) async =>
      web.window.localStorage.setItem(_key(id, name), data);

  Future<void> append(String id, String data) async {
    // Chunks are immutable so a quota failure leaves previous writes intact.
    final index = _nextChunk[id] ?? 0;
    await put(id, 'events.${index.toString().padLeft(8, '0')}', data);
    _nextChunk[id] = index + 1;
  }

  Future<String?> read(String id, String name) async {
    if (name != 'events.jsonl') {
      return web.window.localStorage.getItem(_key(id, name));
    }
    final chunks =
        _keys.where((key) => key.startsWith(_key(id, 'events.'))).toList()
          ..sort();
    return chunks.map((key) => web.window.localStorage.getItem(key)!).join();
  }

  Future<int> eventSize(String id) async =>
      utf8.encode(await read(id, 'events.jsonl') ?? '').length;

  Future<void> remove(String id) async {
    for (final key
        in _keys.where((key) => key.startsWith(_key(id, ''))).toList()) {
      web.window.localStorage.removeItem(key);
    }
    _nextChunk.remove(id);
  }

  Future<Map<String, Object?>> environment() async => {
    'platform': 'web',
    'browserPlatform': web.window.navigator.platform,
  };

  Future<bool> save(String name, Uint8List bytes) async {
    final blob = web.Blob(
      [bytes.toJS].toJS,
      web.BlobPropertyBag(type: 'application/zip'),
    );
    final url = web.URL.createObjectURL(blob);
    final anchor = web.HTMLAnchorElement()
      ..href = url
      ..download = name;
    web.document.body?.append(anchor);
    anchor.click();
    anchor.remove();
    await Future<void>.delayed(const Duration(seconds: 1));
    web.URL.revokeObjectURL(url);
    return true;
  }
}
