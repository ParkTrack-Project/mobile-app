import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../../core/utils/navigation_deeplink.dart';
import '../../../../domain/models/route_result.dart';
import '../../../../core/localization/app_localizations.dart';
import '../../../../core/utils/nav_math.dart';
import 'parking_result_formatter.dart';

@visibleForTesting
String? resolveRouteArrivalText({
  required int? routeDurationSeconds,
  required String? fallbackText,
  DateTime? now,
}) {
  if (routeDurationSeconds == null || routeDurationSeconds <= 0) {
    return fallbackText;
  }
  final arrival = (now ?? DateTime.now()).add(
    Duration(seconds: routeDurationSeconds),
  );
  final hour = arrival.hour.toString().padLeft(2, '0');
  final minute = arrival.minute.toString().padLeft(2, '0');
  return '$hour:$minute';
}

class RoutePreviewSheet extends ConsumerStatefulWidget {
  const RoutePreviewSheet({
    super.key,
    required this.route,
    this.zoneLat,
    this.zoneLon,
    this.onNavigateInApp,
    required this.onClose,
  });

  final ActiveRoute route;
  final double? zoneLat;
  final double? zoneLon;
  final VoidCallback? onNavigateInApp;
  final VoidCallback onClose;

  @override
  ConsumerState<RoutePreviewSheet> createState() => _RoutePreviewSheetState();
}

class _RoutePreviewSheetState extends ConsumerState<RoutePreviewSheet> {
  bool _launching = false;
  late DateTime _arrivalCalculatedAt;

  @override
  void initState() {
    super.initState();
    _arrivalCalculatedAt = DateTime.now();
  }

  @override
  void didUpdateWidget(covariant RoutePreviewSheet oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.route, widget.route)) {
      _arrivalCalculatedAt = DateTime.now();
    }
  }

  String _formatArrival(String iso, AppStrings s) {
    final dt = DateTime.tryParse(iso)?.toLocal();
    if (dt == null) return iso;
    final mins = dt.difference(DateTime.now()).inMinutes;
    if (mins > 0 && mins <= 90) return '${s.inWord} $mins ${s.minutesSign}';
    final hh = dt.hour.toString().padLeft(2, '0');
    final mm = dt.minute.toString().padLeft(2, '0');
    return '$hh:$mm';
  }

  Future<void> _launchNavigator() async {
    setState(() => _launching = true);
    try {
      final url = widget.route.deeplinkUrl;
      final lat = widget.zoneLat;
      final lon = widget.zoneLon;
      if (lat != null && lon != null) {
        await openYandexMapsRoute(lat, lon);
      } else if (url != null) {
        await openYandexMapsUrl(url);
      } else {
        if (mounted) {
          final s = ref.read(l10nProvider);
          ScaffoldMessenger.of(
            context,
          ).showSnackBar(SnackBar(content: Text(s.pointLookupError)));
        }
        return;
      }
    } catch (error, stackTrace) {
      if (mounted) {
        final s = ref.read(l10nProvider);
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(s.externalMapOpenError)));
        debugPrint('Failed to open Yandex Maps: $error\n$stackTrace');
      }
    } finally {
      if (mounted) setState(() => _launching = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(l10nProvider);
    final theme = Theme.of(context);
    final selectedCandidates = widget.route.candidates.where(
      (candidate) => candidate.zoneId == widget.route.selectedZoneId,
    );
    final candidate =
        selectedCandidates.firstOrNull ?? widget.route.candidates.firstOrNull;
    final routeDistance =
        widget.route.routeDistanceMeters ??
        parkingPolylineLengthMeters(candidate?.routePolyline);
    final routeDuration =
        widget.route.routeDurationSeconds ??
        candidate?.durationFromOriginSeconds;
    final destinationDistance = candidate?.distanceToDestinationMeters;
    final serverArrival = widget.route.arrivalTime;
    final arrivalText = resolveRouteArrivalText(
      routeDurationSeconds: routeDuration,
      fallbackText: serverArrival == null
          ? null
          : _formatArrival(serverArrival, s),
      now: _arrivalCalculatedAt,
    );
    return Material(
      color: theme.colorScheme.surface,
      borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
      clipBehavior: Clip.antiAlias,
      elevation: 4,
      child: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560),
          child: SingleChildScrollView(
            padding: EdgeInsets.fromLTRB(
              20,
              10,
              20,
              12 + MediaQuery.paddingOf(context).bottom,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        s.routeReady,
                        style: theme.textTheme.titleMedium,
                      ),
                    ),
                    IconButton(
                      tooltip: s.close,
                      onPressed: widget.onClose,
                      icon: const Icon(Icons.close),
                    ),
                  ],
                ),
                Wrap(
                  spacing: 16,
                  runSpacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    if (routeDuration != null)
                      Text(
                        formatNavDuration(routeDuration, s),
                        style: theme.textTheme.headlineSmall?.copyWith(
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    if (routeDistance != null)
                      Text(
                        formatPreviewDistance(routeDistance, s),
                        style: theme.textTheme.titleMedium,
                      ),
                    if (arrivalText != null)
                      Semantics(
                        label: s.arrival,
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(Icons.schedule, size: 17),
                            const SizedBox(width: 5),
                            Text(arrivalText),
                          ],
                        ),
                      ),
                  ],
                ),
                if (destinationDistance != null)
                  _RouteFact(
                    icon: Icons.directions_walk,
                    label: s.toDestination,
                    value: [
                      formatPreviewDistance(destinationDistance, s),
                      ?formatParkingWalkingDuration(destinationDistance, s),
                    ].join(' • '),
                  ),
                const SizedBox(height: 12),
                if (widget.onNavigateInApp != null)
                  FilledButton.icon(
                    onPressed: widget.onNavigateInApp,
                    icon: const Icon(Icons.navigation_rounded),
                    label: Text(s.startNavigationAction),
                  ),
                const SizedBox(height: 8),
                FilledButton.tonalIcon(
                  onPressed: _launching ? null : _launchNavigator,
                  icon: const Icon(Icons.open_in_new),
                  label: Text(_launching ? s.searching : s.openInYandexMaps),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _RouteFact extends StatelessWidget {
  const _RouteFact({
    required this.icon,
    required this.label,
    required this.value,
  });

  final IconData icon;
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 5),
      child: Row(
        children: [
          Icon(icon, size: 18, color: colors.primary),
          const SizedBox(width: 8),
          Text(
            label,
            style: TextStyle(color: colors.onSurfaceVariant, fontSize: 13),
          ),
          const SizedBox(width: 5),
          Expanded(
            child: Text(
              value,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
            ),
          ),
        ],
      ),
    );
  }
}
