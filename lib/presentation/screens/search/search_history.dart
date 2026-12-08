import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/storage/settings_storage.dart';
import '../../providers/settings_provider.dart';

class SearchHistoryEntry {
  const SearchHistoryEntry(
    this.title, {
    this.address,
    this.latitude,
    this.longitude,
  });

  final String title;
  final String? address;
  final double? latitude;
  final double? longitude;

  bool get isPlace => latitude != null && longitude != null;

  String get key => isPlace
      ? 'place:${latitude!.toStringAsFixed(5)},${longitude!.toStringAsFixed(5)}:${title.toLowerCase()}'
      : 'query:${title.toLowerCase().replaceAll(RegExp(r'\s+'), ' ')}';

  static SearchHistoryEntry? decode(Object? value) {
    if (value is! Map || value['title'] is! String) return null;
    final title = (value['title'] as String).trim();
    if (title.isEmpty) return null;
    final latitude = value['latitude'];
    final longitude = value['longitude'];
    if (latitude == null && longitude == null) return SearchHistoryEntry(title);
    if (latitude is! num ||
        longitude is! num ||
        !latitude.isFinite ||
        !longitude.isFinite ||
        latitude.abs() > 90 ||
        longitude.abs() > 180) {
      return null;
    }
    return SearchHistoryEntry(
      title,
      address: value['address'] is String ? value['address'] as String : null,
      latitude: latitude.toDouble(),
      longitude: longitude.toDouble(),
    );
  }

  Map<String, Object?> toJson() => {
    'title': title,
    'address': address,
    'latitude': latitude,
    'longitude': longitude,
  };
}

class SearchHistory extends StateNotifier<List<SearchHistoryEntry>> {
  SearchHistory(this._storage) : super(const []) {
    _pending = _load();
  }

  static const limit = 30;
  final SettingsStorage _storage;
  late Future<void> _pending;

  Future<void> _load() async {
    try {
      final raw = await _storage.readSearchHistory();
      if (!mounted || raw == null) return;
      final values = jsonDecode(raw);
      if (values is! List) return;
      final entries = <String, SearchHistoryEntry>{};
      for (final value in values) {
        final entry = SearchHistoryEntry.decode(value);
        if (entry != null) entries.putIfAbsent(entry.key, () => entry);
        if (entries.length == limit) break;
      }
      state = List.unmodifiable(entries.values);
    } catch (_) {
      // History is optional and can be absent or unreadable.
    }
  }

  void remember(SearchHistoryEntry entry) {
    _update(
      (entries) => [
        entry,
        ...entries
            .where((previous) => previous.key != entry.key)
            .take(limit - 1),
      ],
    );
  }

  void remove(String key) =>
      _update((entries) => entries.where((entry) => entry.key != key).toList());

  void clear() => _update((_) => []);

  void _update(
    List<SearchHistoryEntry> Function(List<SearchHistoryEntry>) change,
  ) {
    _pending = _pending.then((_) async {
      if (!mounted) return;
      state = List.unmodifiable(change(state));
      try {
        await _storage.saveSearchHistory(jsonEncode(state));
      } catch (_) {
        // Keep the current session usable if persistent storage is unavailable.
      }
    });
  }
}

final searchHistoryProvider =
    StateNotifierProvider<SearchHistory, List<SearchHistoryEntry>>(
      (ref) => SearchHistory(ref.watch(settingsStorageProvider)),
    );
