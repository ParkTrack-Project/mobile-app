import 'dart:async';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:geolocator/geolocator.dart';
import 'package:go_router/go_router.dart';
import 'package:pointer_interceptor/pointer_interceptor.dart';
import '../../providers/routing_provider.dart';
import '../../providers/app_providers.dart';
import '../map/widgets/parking_result_formatter.dart';
import '../../../core/localization/app_localizations.dart';
import 'place_search_models.dart';
import 'place_search_service.dart';
import 'search_history.dart';
import '../../widgets/content_skeleton.dart';

class SearchScreen extends ConsumerStatefulWidget {
  const SearchScreen({super.key, this.initialQuery});

  final String? initialQuery;

  @override
  ConsumerState<SearchScreen> createState() => _SearchScreenState();
}

class _SearchScreenState extends ConsumerState<SearchScreen> {
  // Prefer results around the current map center without restricting a query
  // that explicitly names another city.
  static const double _biasLatDelta = 1.0;
  static const double _biasLonDelta = 1.5;
  // Fallback if location/camera position unknown — center of Russia.
  static const PlaceSearchBounds _russiaBoundingBox = PlaceSearchBounds(
    south: 41.0,
    west: 19.0,
    north: 82.0,
    east: 169.0,
  );

  final _controller = TextEditingController();
  final _focusNode = FocusNode();
  final _searchService = PlaceSearchService();
  Timer? _debounce;
  List<PlaceSuggestion> _suggestions = [];
  bool _loading = false;
  int _suggestSeq = 0;

  @override
  void initState() {
    super.initState();
    _focusNode.addListener(_onFocusChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _focusNode.requestFocus();
      final q = widget.initialQuery ?? ref.read(searchQueryProvider);
      if (q != null && q.isNotEmpty) {
        _controller.text = q;
        ref.read(searchQueryProvider.notifier).state = q;
        _suggest(q);
      }
    });
  }

  void _onFocusChanged() {
    if (_controller.text.trim().isEmpty) setState(() {});
  }

  void _submit(String input) {
    final query = input.trim();
    if (query.isEmpty) return;
    _debounce?.cancel();
    ref
        .read(searchHistoryProvider.notifier)
        .remember(SearchHistoryEntry(query));
    unawaited(_suggest(query));
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _searchService.dispose();
    _controller.dispose();
    _focusNode.removeListener(_onFocusChanged);
    _focusNode.dispose();
    super.dispose();
  }

  void _onChanged(String text) {
    ref.read(searchQueryProvider.notifier).state = text;
    _debounce?.cancel();
    _suggestSeq++;
    if (text.trim().isEmpty) {
      setState(() {
        _suggestions = [];
        _loading = false;
      });
      return;
    }
    setState(() {});
    _debounce = Timer(
      const Duration(milliseconds: 300),
      () => _suggest(text.trim()),
    );
  }

  double _clamp(double value, double min, double max) {
    if (value < min) return min;
    if (value > max) return max;
    return value;
  }

  PlaceSearchBounds _buildLocalBoundingBox(SearchBias bias) {
    final south = bias.south;
    final west = bias.west;
    final north = bias.north;
    final east = bias.east;
    if (south != null &&
        west != null &&
        north != null &&
        east != null &&
        north > south &&
        east > west) {
      return PlaceSearchBounds(
        south: south,
        west: west,
        north: north,
        east: east,
      );
    }

    final fallbackSouth = _clamp(bias.latitude - _biasLatDelta, -90.0, 90.0);
    final fallbackNorth = _clamp(bias.latitude + _biasLatDelta, -90.0, 90.0);
    final fallbackWest = _clamp(bias.longitude - _biasLonDelta, -180.0, 180.0);
    final fallbackEast = _clamp(bias.longitude + _biasLonDelta, -180.0, 180.0);
    return PlaceSearchBounds(
      south: fallbackSouth,
      west: fallbackWest,
      north: fallbackNorth,
      east: fallbackEast,
    );
  }

  Future<List<PlaceSuggestion>> _loadSuggestions(
    String text,
    PlaceSearchBounds boundingBox,
  ) => _searchService.suggestions(text, boundingBox);

  Future<PlaceSearchPoint?> _searchPointByText(
    String text,
    PlaceSearchBounds boundingBox,
  ) => _searchService.pointByText(text, boundingBox);

  Future<void> _suggest(String text) async {
    if (!mounted) return;
    final seq = ++_suggestSeq;
    setState(() => _loading = true);
    final s = ref.read(l10nProvider);
    try {
      final searchBias = ref.read(searchBiasProvider);
      final bbox = searchBias == null
          ? _russiaBoundingBox
          : _buildLocalBoundingBox(searchBias);
      final items = await _loadSuggestions(text, bbox);
      if (!mounted || seq != _suggestSeq) return;
      setState(() {
        _suggestions = items;
        _loading = false;
      });
    } on TimeoutException {
      if (!mounted || seq != _suggestSeq) return;
      setState(() => _loading = false);
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(s.searchTimeout)));
    } catch (_) {
      if (!mounted || seq != _suggestSeq) return;
      setState(() => _loading = false);
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(s.searchError)));
    }
  }

  void _selectDestination(Destination destination) {
    if (!destination.latitude.isFinite ||
        !destination.longitude.isFinite ||
        destination.latitude.abs() > 90 ||
        destination.longitude.abs() > 180) {
      setState(() => _loading = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(ref.read(l10nProvider).pointLookupError)),
      );
      return;
    }
    final name = destination.name;
    if (name != null && name.trim().isNotEmpty) {
      ref
          .read(searchHistoryProvider.notifier)
          .remember(
            SearchHistoryEntry(
              name,
              address: destination.address,
              latitude: destination.latitude,
              longitude: destination.longitude,
            ),
          );
    }
    ref.read(routingProvider.notifier).reset();
    ref.read(destinationProvider.notifier).state = destination;
    context.pop();
  }

  Future<void> _onSuggestionTap(PlaceSuggestion item) async {
    _debounce?.cancel();
    final selection = ++_suggestSeq;
    _focusNode.unfocus();
    if (item.latitude != null && item.longitude != null) {
      _selectDestination(
        Destination(
          latitude: item.latitude!,
          longitude: item.longitude!,
          name: item.title,
          address: item.subtitle,
        ),
      );
      return;
    }

    setState(() {
      _loading = true;
      _suggestions = [];
    });
    final s = ref.read(l10nProvider);
    try {
      final searchBias = ref.read(searchBiasProvider);
      final bbox = searchBias == null
          ? _russiaBoundingBox
          : _buildLocalBoundingBox(searchBias);
      final point = await _searchPointByText(item.searchText, bbox);
      if (!mounted || selection != _suggestSeq) return;
      if (point == null) {
        setState(() => _loading = false);
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(s.pointLookupError)));
        return;
      }
      _selectDestination(
        Destination(
          latitude: point.latitude,
          longitude: point.longitude,
          name: item.title,
          address: item.subtitle,
        ),
      );
    } on TimeoutException {
      if (!mounted || selection != _suggestSeq) return;
      setState(() => _loading = false);
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(s.pointLookupTimeout)));
    } catch (_) {
      if (!mounted || selection != _suggestSeq) return;
      setState(() => _loading = false);
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(s.searchError)));
    }
  }

  void _reopen(SearchHistoryEntry entry) {
    if (entry.isPlace) {
      _selectDestination(
        Destination(
          latitude: entry.latitude!,
          longitude: entry.longitude!,
          name: entry.title,
          address: entry.address,
        ),
      );
      return;
    }
    _controller.value = TextEditingValue(
      text: entry.title,
      selection: TextSelection.collapsed(offset: entry.title.length),
    );
    ref.read(searchQueryProvider.notifier).state = entry.title;
    _submit(entry.title);
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(l10nProvider);
    final theme = Theme.of(context);
    final history = ref.watch(searchHistoryProvider);
    final showHistory =
        _focusNode.hasFocus &&
        _controller.text.trim().isEmpty &&
        history.isNotEmpty;
    return PointerInterceptor(
      intercepting: kIsWeb,
      child: Scaffold(
        appBar: AppBar(
          backgroundColor: theme.colorScheme.surface,
          elevation: 0,
          leading: IconButton(
            icon: const Icon(Icons.arrow_back),
            onPressed: () => context.pop(),
          ),
          titleSpacing: 0,
          title: TextField(
            controller: _controller,
            focusNode: _focusNode,
            onChanged: _onChanged,
            onSubmitted: _submit,
            textInputAction: TextInputAction.search,
            decoration: InputDecoration(
              hintText: s.searchHint,
              hintStyle: TextStyle(color: theme.hintColor),
              border: InputBorder.none,
            ),
          ),
          actions: [
            if (_controller.text.isNotEmpty)
              IconButton(
                icon: const Icon(Icons.close),
                onPressed: () {
                  _controller.clear();
                  _onChanged('');
                  _focusNode.requestFocus();
                },
              ),
          ],
          bottom: PreferredSize(
            preferredSize: const Size.fromHeight(1),
            child: Divider(height: 1, color: theme.dividerColor),
          ),
        ),
        body: showHistory
            ? TextFieldTapRegion(
                child: ListView.builder(
                  itemCount: history.length + 1,
                  itemBuilder: (context, index) {
                    final notifier = ref.read(searchHistoryProvider.notifier);
                    if (index == 0) {
                      return ListTile(
                        title: Text(s.recentSearches),
                        trailing: IconButton(
                          tooltip: s.clearSearchHistory,
                          icon: const Icon(Icons.delete_outline),
                          onPressed: () async {
                            final clear = await showDialog<bool>(
                              context: context,
                              builder: (context) => AlertDialog(
                                title: Text(s.clearSearchHistory),
                                actions: [
                                  TextButton(
                                    onPressed: () =>
                                        Navigator.pop(context, false),
                                    child: Text(s.cancel),
                                  ),
                                  TextButton(
                                    onPressed: () =>
                                        Navigator.pop(context, true),
                                    child: Text(s.clearSearchHistory),
                                  ),
                                ],
                              ),
                            );
                            if (!mounted) return;
                            if (clear == true) notifier.clear();
                            if (mounted) _focusNode.requestFocus();
                          },
                        ),
                      );
                    }
                    final entry = history[index - 1];
                    return ListTile(
                      dense: true,
                      leading: Icon(
                        entry.isPlace ? Icons.place_outlined : Icons.history,
                      ),
                      title: Text(
                        entry.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      subtitle: entry.address == null
                          ? null
                          : Text(
                              entry.address!,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                            ),
                      trailing: IconButton(
                        tooltip: s.removeSearchHistoryEntry,
                        onPressed: () => notifier.remove(entry.key),
                        icon: const Icon(Icons.close, size: 20),
                      ),
                      onTap: () => _reopen(entry),
                    );
                  },
                ),
              )
            : _loading
            ? ResultsSkeleton(label: s.searching)
            : _suggestions.isEmpty
            ? _EmptyState(hasQuery: _controller.text.isNotEmpty)
            : ListView.builder(
                itemCount: _suggestions.length,
                itemBuilder: (_, i) {
                  final item = _suggestions[i];
                  final origin = ref
                      .read(preferredLocationServiceProvider)
                      .recentAcceptedPosition;
                  final latitude = item.latitude;
                  final longitude = item.longitude;
                  final meters =
                      origin == null ||
                          latitude == null ||
                          longitude == null ||
                          !latitude.isFinite ||
                          !longitude.isFinite
                      ? null
                      : Geolocator.distanceBetween(
                          origin.latitude,
                          origin.longitude,
                          latitude,
                          longitude,
                        ).round();
                  return ListTile(
                    leading: Icon(Icons.place_outlined, color: theme.hintColor),
                    title: Text(
                      item.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    trailing: meters == null
                        ? null
                        : Text(formatParkingDistance(meters, s) ?? ''),
                    subtitle: item.subtitle != null
                        ? Text(
                            item.subtitle!,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: theme.hintColor,
                              fontSize: 13,
                            ),
                          )
                        : null,
                    onTap: () => _onSuggestionTap(item),
                  );
                },
              ),
      ),
    );
  }
}

class _EmptyState extends ConsumerWidget {
  const _EmptyState({required this.hasQuery});

  final bool hasQuery;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(l10nProvider);
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            hasQuery ? Icons.search_off : Icons.search,
            size: 56,
            color: Theme.of(context).dividerColor,
          ),
          const SizedBox(height: 16),
          Text(
            hasQuery ? s.searchNoResults : s.searchHint,
            style: TextStyle(color: Theme.of(context).hintColor, fontSize: 15),
          ),
        ],
      ),
    );
  }
}
