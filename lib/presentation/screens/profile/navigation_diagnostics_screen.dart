import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:pointer_interceptor/pointer_interceptor.dart';
import 'package:share_plus/share_plus.dart';

import '../../../core/services/navigation_recorder.dart';
import '../../providers/settings_provider.dart';
import '../../providers/app_providers.dart';
import '../../providers/navigation_provider.dart';

class NavigationDiagnosticsScreen extends ConsumerStatefulWidget {
  const NavigationDiagnosticsScreen({super.key});

  @override
  ConsumerState<NavigationDiagnosticsScreen> createState() =>
      _NavigationDiagnosticsScreenState();
}

class _NavigationDiagnosticsScreenState
    extends ConsumerState<NavigationDiagnosticsScreen> {
  final _recorder = NavigationRecorder.instance;
  late Future<List<SavedTrip>> _trips = _recorder.savedTrips();
  bool _fileBusy = false;

  bool get _ru => Localizations.localeOf(context).languageCode == 'ru';
  String _text(String ru, String en) => _ru ? ru : en;

  Future<void> _fileAction(Future<void> Function() action) async {
    setState(() => _fileBusy = true);
    try {
      await action();
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              _text('Операция с записью не удалась', 'Recording action failed'),
            ),
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          _fileBusy = false;
          _trips = _recorder.savedTrips();
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => PointerInterceptor(
    intercepting: kIsWeb,
    child: Scaffold(
      appBar: AppBar(title: Text(_text('Диагностика', 'Diagnostics'))),
      body: ListenableBuilder(
        listenable: _recorder,
        builder: (context, _) => ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Text(
              _text(
                'Запись содержит координаты и маршрут. Она хранится на этом устройстве.',
                'Recordings contain coordinates and route geometry and are stored on this device.',
              ),
            ),
            const SizedBox(height: 12),
            FilledButton.icon(
              onPressed: _recorder.busy || _fileBusy
                  ? null
                  : () async {
                      if (_recorder.recording) {
                        await _recorder.stop();
                      } else {
                        final settings = ref.read(settingsProvider);
                        await _recorder.start(
                          markerLights: settings.navigationMarkerLights,
                          trafficLayer: settings.trafficLayerVisible,
                          networkProviderAvailable: ref
                              .read(preferredLocationServiceProvider)
                              .networkProviderAvailable,
                          initialState: _initialState(settings),
                        );
                      }
                      if (mounted) {
                        setState(() => _trips = _recorder.savedTrips());
                      }
                    },
              icon: Icon(
                _recorder.recording ? Icons.stop : Icons.fiber_manual_record,
              ),
              label: Text(
                _recorder.recording
                    ? _text('Остановить запись', 'Stop recording')
                    : _text('Начать запись', 'Start recording'),
              ),
            ),
            if (_recorder.recording || _recorder.size > 0) _summary(),
            if (_recorder.error case final error?)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(switch (error) {
                  'storage_full' => _text(
                    'Удалите одну из записей',
                    'Delete a saved recording to make space',
                  ),
                  'recording_limit' => _text(
                    'Достигнут предел размера записи',
                    'Recording size limit reached',
                  ),
                  _ => _text(
                    'Не удалось сохранить запись',
                    'Could not store recording',
                  ),
                }),
              ),
            const SizedBox(height: 12),
            Text(
              _text('Сохранённые записи', 'Saved recordings'),
              style: Theme.of(context).textTheme.titleMedium,
            ),
            FutureBuilder<List<SavedTrip>>(
              future: _trips,
              builder: (context, snapshot) {
                if (snapshot.hasError) {
                  return Text(
                    _text('Записи недоступны', 'Recordings unavailable'),
                  );
                }
                if (!snapshot.hasData) return const LinearProgressIndicator();
                final trips = snapshot.requireData;
                if (trips.isEmpty) {
                  return Text(_text('Записей пока нет', 'No saved recordings'));
                }
                return Column(
                  children: [for (final trip in trips) _tripTile(trip)],
                );
              },
            ),
          ],
        ),
      ),
    ),
  );

  Widget _summary() {
    final latest = _recorder.latest;
    final nativeSpeed = latest?['speedValid'] == true ? latest!['speed'] : null;
    final rates = _recorder.rawHertz.entries
        .map((item) => '${item.key} ${item.value.toStringAsFixed(1)} Hz')
        .join(' · ');
    final providers = _recorder.providers.entries
        .map((item) => '${item.key} ${item.value ? "✓" : "×"}')
        .join(' · ');
    String number(Object? value) =>
        value is num && value.isFinite ? value.toStringAsFixed(1) : '—';
    return ListTile(
      contentPadding: EdgeInsets.zero,
      title: Text(
        '${_recorder.elapsed.toString().split('.').first} · ${_bytes(_recorder.size)}',
      ),
      subtitle: Text(
        [
          if (providers.isNotEmpty) providers,
          if (rates.isNotEmpty) rates,
          '${_text('Принято', 'Accepted')} ${number(_recorder.acceptedHertz)} Hz',
          '${_text('Возраст', 'Age')} ${_recorder.measurementAgeMs ?? '—'} ms · '
              '${_text('Точность', 'Accuracy')} ${number(latest?['accuracy'])} m',
          '${_text('Скорость датчика', 'Native speed')} '
              '${number(nativeSpeed)} m/s · '
              '${_text('Оценка', 'Estimate')} ${number(_recorder.estimatedSpeed)} km/h',
          '${_text('Навигация', 'Navigation')} ${_recorder.navigation ?? '—'}',
        ].join('\n'),
      ),
    );
  }

  Map<String, Object?> _initialState(dynamic settings) {
    final location = ref.read(preferredLocationServiceProvider);
    final navigation = ref.read(navigationProvider);
    return {
      'location': location.diagnosticState(),
      'navigation': navigation == null
          ? null
          : {
              'state': navigation.isRecalculating
                  ? 'recalculating'
                  : navigation.isOffRoute
                  ? 'off_route'
                  : 'guiding',
              'route': [
                for (final point in navigation.route)
                  [point.latitude, point.longitude],
              ],
              'currentPosition': [
                navigation.currentPosition.latitude,
                navigation.currentPosition.longitude,
              ],
              'confirmedMeters': navigation.confirmedProgressMeters,
              'sessionTravelledMeters': navigation.sessionTravelledMeters,
              'remainingMeters': navigation.remainingMeters,
              'maneuver': navigation.nextTurn?.direction.name,
              'maneuverMeters': navigation.nextTurn?.distanceMeters,
              'snapped': navigation.isSnapped,
              'heading': navigation.heading,
            },
      'camera': null,
      'presentation': null,
      'warnings': null,
      'panels': null,
      'configuration': {
        'markerLights': settings.navigationMarkerLights,
        'trafficLayer': settings.trafficLayerVisible,
      },
    };
  }

  Widget _tripTile(SavedTrip trip) {
    final date = DateTime.fromMicrosecondsSinceEpoch(int.parse(trip.id));
    final local = MaterialLocalizations.of(context);
    final name = 'ParkTrack-trip-${trip.id}.zip';
    return ListTile(
      contentPadding: EdgeInsets.zero,
      title: Text(
        '${local.formatShortDate(date)} ${local.formatTimeOfDay(TimeOfDay.fromDateTime(date))}',
      ),
      subtitle: Text(
        '${_bytes(trip.bytes)}${trip.complete ? '' : _text(' · Восстановлена', ' · Recovered')}',
      ),
      trailing: Wrap(
        children: [
          if (kIsWeb || defaultTargetPlatform == TargetPlatform.android)
            IconButton(
              tooltip: _text('Сохранить ZIP', 'Save ZIP'),
              icon: const Icon(Icons.download),
              onPressed: _fileBusy
                  ? null
                  : () => _fileAction(() async {
                      await _recorder.storage.save(
                        name,
                        await _recorder.archive(trip.id),
                      );
                    }),
            ),
          if (!kIsWeb)
            IconButton(
              tooltip: _text('Поделиться ZIP', 'Share ZIP'),
              icon: const Icon(Icons.share_outlined),
              onPressed: _fileBusy
                  ? null
                  : () => _fileAction(() async {
                      await SharePlus.instance.share(
                        ShareParams(
                          files: [
                            XFile.fromData(
                              await _recorder.archive(trip.id),
                              mimeType: 'application/zip',
                            ),
                          ],
                          fileNameOverrides: [name],
                        ),
                      );
                    }),
            ),
          IconButton(
            tooltip: _text('Удалить запись', 'Delete recording'),
            icon: const Icon(Icons.delete_outline),
            onPressed: _fileBusy
                ? null
                : () async {
                    final confirmed = await showDialog<bool>(
                      context: context,
                      builder: (context) => AlertDialog(
                        title: Text(
                          _text('Удалить запись?', 'Delete recording?'),
                        ),
                        actions: [
                          TextButton(
                            onPressed: () => Navigator.pop(context, false),
                            child: Text(local.cancelButtonLabel),
                          ),
                          TextButton(
                            onPressed: () => Navigator.pop(context, true),
                            child: Text(_text('Удалить', 'Delete')),
                          ),
                        ],
                      ),
                    );
                    if (confirmed == true && mounted) {
                      await _fileAction(() => _recorder.delete(trip.id));
                    }
                  },
          ),
        ],
      ),
    );
  }

  String _bytes(int bytes) => '${(bytes / 1024).toStringAsFixed(1)} KiB';
}

class NavigationRecordingIndicator extends StatelessWidget {
  const NavigationRecordingIndicator({super.key});

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: NavigationRecorder.instance,
    builder: (context, _) => NavigationRecorder.instance.recording
        ? Positioned(
            top: MediaQuery.paddingOf(context).top + 5,
            right: 6,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Semantics(
                  label: Localizations.localeOf(context).languageCode == 'ru'
                      ? 'Идёт запись поездки'
                      : 'Recording trip',
                  child: const Icon(
                    Icons.fiber_manual_record,
                    size: 12,
                    color: Colors.red,
                  ),
                ),
                IconButton(
                  tooltip: Localizations.localeOf(context).languageCode == 'ru'
                      ? 'Отметить проблему'
                      : 'Bookmark diagnostic moment',
                  visualDensity: VisualDensity.compact,
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints.tightFor(
                    width: 32,
                    height: 32,
                  ),
                  icon: const Icon(Icons.bookmark_add_outlined, size: 18),
                  onPressed: () {
                    NavigationRecorder.instance.bookmark();
                    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
                      SnackBar(
                        duration: const Duration(milliseconds: 900),
                        content: Text(
                          Localizations.localeOf(context).languageCode == 'ru'
                              ? 'Момент отмечен'
                              : 'Moment bookmarked',
                        ),
                      ),
                    );
                  },
                ),
              ],
            ),
          )
        : const SizedBox.shrink(),
  );
}
