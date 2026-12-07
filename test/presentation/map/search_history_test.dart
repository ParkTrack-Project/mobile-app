import 'package:flutter_test/flutter_test.dart';
import 'package:mobile/core/storage/settings_storage.dart';
import 'package:mobile/presentation/screens/search/search_history.dart';

class _MemorySettings extends SettingsStorage {
  String? history;

  @override
  Future<String?> readSearchHistory() async => history;

  @override
  Future<void> saveSearchHistory(String value) async => history = value;
}

void main() {
  test(
    'history persists, caps entries, deduplicates and supports deletion',
    () async {
      final storage = _MemorySettings();
      final history = SearchHistory(storage);
      for (var index = 0; index < 35; index++) {
        history.remember(SearchHistoryEntry('Query $index'));
      }
      history.remember(const SearchHistoryEntry('query 34'));
      const place = SearchHistoryEntry(
        'Station',
        address: 'Station Square',
        latitude: 61.79,
        longitude: 34.35,
      );
      history.remember(place);
      await Future<void>.delayed(Duration.zero);
      history.dispose();

      final reopened = SearchHistory(storage);
      await Future<void>.delayed(Duration.zero);
      expect(reopened.state, hasLength(30));
      expect(reopened.state.first.address, 'Station Square');
      expect(reopened.state[1].title, 'query 34');
      reopened.remove(place.key);
      await Future<void>.delayed(Duration.zero);
      expect(reopened.state.first.isPlace, isFalse);
      reopened.clear();
      await Future<void>.delayed(Duration.zero);
      expect(storage.history, '[]');
      reopened.dispose();
    },
  );
}
