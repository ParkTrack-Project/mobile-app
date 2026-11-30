import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../../core/theme/app_colors.dart';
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
      color: Colors.transparent,
      child: Container(
        decoration: BoxDecoration(
          color: Theme.of(context).colorScheme.surface,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
        ),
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
              Center(
                child: Container(
                  width: 40,
                  height: 4,
                  decoration: BoxDecoration(
                    color: Colors.grey[300],
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      s.routeReady,
                      style: const TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: s.close,
                    onPressed: widget.onClose,
                    icon: const Icon(Icons.close),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              if (arrivalText != null)
                _RouteFact(
                  icon: Icons.schedule,
                  label: s.arrival,
                  value: arrivalText,
                ),
              if (routeDistance != null || routeDuration != null)
                _RouteFact(
                  icon: Icons.directions_car_outlined,
                  label: s.fromYou,
                  value: [
                    if (routeDistance != null)
                      formatPreviewDistance(routeDistance, s),
                    if (routeDuration != null)
                      formatNavDuration(routeDuration, s),
                  ].join(' • '),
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
                  onPressed: () {
                    widget.onNavigateInApp!();
                  },
                  icon: const Icon(Icons.navigation_rounded),
                  label: Text(s.goAction),
                ),
              const SizedBox(height: 8),
              FilledButton.icon(
                style: FilledButton.styleFrom(
                  backgroundColor: widget.onNavigateInApp != null
                      ? Theme.of(context).colorScheme.surface
                      : null,
                  foregroundColor: widget.onNavigateInApp != null
                      ? AppColors.primary
                      : null,
                  side: widget.onNavigateInApp != null
                      ? const BorderSide(color: AppColors.primary)
                      : null,
                ),
                onPressed: _launching ? null : _launchNavigator,
                icon: const Icon(Icons.open_in_new),
                label: Text(_launching ? s.searching : s.openInYandexMaps),
              ),
            ],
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
            '$label:',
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
