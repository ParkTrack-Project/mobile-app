import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/localization/app_localizations.dart';
import '../../../../core/utils/nav_math.dart';
import '../route_alternatives.dart';
import 'parking_result_formatter.dart';
import 'route_calculation_indicator.dart';
import 'route_preview_sheet.dart' show resolveRouteArrivalText;

class RouteSelectionPanel extends ConsumerWidget {
  const RouteSelectionPanel({
    super.key,
    required this.options,
    required this.selected,
    required this.onSelect,
    required this.onStart,
    required this.onClose,
    this.onBack,
    this.onRetry,
    this.loading = false,
    this.error,
    this.active = false,
    this.startLabel,
    this.previewWalkingDistanceMeters,
  });

  final List<RouteOption> options;
  final RouteOption? selected;
  final ValueChanged<RouteOption> onSelect;
  final VoidCallback? onStart;
  final VoidCallback onClose;
  final VoidCallback? onBack;
  final VoidCallback? onRetry;
  final bool loading;
  final bool active;
  final String? error;
  final String? startLabel;
  final int? previewWalkingDistanceMeters;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(l10nProvider);
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final arrival = active
        ? null
        : resolveRouteArrivalText(
            routeDurationSeconds: selected?.route.durationSeconds.round(),
            fallbackText: null,
          );
    return Align(
      heightFactor: 1,
      alignment: Alignment.bottomCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 560),
        child: Material(
          elevation: 10,
          color: colors.surface,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(12, 4, 12, 10),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    IconButton(
                      onPressed: onBack ?? onClose,
                      tooltip: s.backToResults,
                      icon: const Icon(Icons.arrow_back),
                    ),
                    Expanded(
                      child: active
                          ? const SizedBox.shrink()
                          : Text(
                              s.routeReady,
                              style: theme.textTheme.titleMedium,
                            ),
                    ),
                    IconButton(
                      onPressed: onClose,
                      tooltip: s.close,
                      icon: const Icon(Icons.close),
                    ),
                  ],
                ),
                if (loading) RouteCalculationIndicator(label: s.routeBuilding),
                if (error case final message?)
                  Row(
                    children: [
                      Expanded(child: Text(message)),
                      if (onRetry != null)
                        IconButton(
                          onPressed: onRetry,
                          tooltip: s.retry,
                          icon: const Icon(Icons.refresh),
                        ),
                    ],
                  ),
                if (options.isNotEmpty)
                  LayoutBuilder(
                    builder: (context, constraints) {
                      final minimum =
                          108.0 * MediaQuery.textScalerOf(context).scale(1);
                      final count = options.length;
                      final width =
                          ((constraints.maxWidth - 8 * (count - 1)) / count)
                              .clamp(minimum, double.infinity);
                      return SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: IntrinsicHeight(
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              for (var index = 0; index < count; index++) ...[
                                if (index > 0) const SizedBox(width: 8),
                                SizedBox(
                                  width: width,
                                  child: _option(context, s, options[index]),
                                ),
                              ],
                            ],
                          ),
                        ),
                      );
                    },
                  ),
                if (options.isNotEmpty) ...[
                  if (arrival != null ||
                      (!active && previewWalkingDistanceMeters != null))
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Wrap(
                        spacing: 16,
                        runSpacing: 4,
                        children: [
                          if (arrival != null) Text('${s.arrival} $arrival'),
                          if (previewWalkingDistanceMeters case final distance?
                              when !active)
                            Text(
                              [
                                s.toDestination,
                                formatNavDistance(distance, s),
                                ?formatParkingWalkingDuration(distance, s),
                              ].join(' • '),
                            ),
                        ],
                      ),
                    ),
                  const SizedBox(height: 8),
                  FilledButton(
                    onPressed:
                        selected?.route.hasValidGeometry == true &&
                            options.contains(selected)
                        ? onStart
                        : null,
                    style: FilledButton.styleFrom(
                      minimumSize: const Size.fromHeight(48),
                    ),
                    child: Text(
                      startLabel ??
                          (active && selected?.guided == true
                              ? s.continueNavigation
                              : s.startRouteOption),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _option(BuildContext context, AppStrings s, RouteOption option) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final isSelected = identical(selected, option);
    final route = option.route;
    return Semantics(
      selected: isSelected,
      inMutuallyExclusiveGroup: true,
      child: Card.outlined(
        margin: EdgeInsets.zero,
        color: isSelected ? colors.primaryContainer : colors.surface,
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => onSelect(option),
          child: Padding(
            padding: const EdgeInsets.all(9),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        route.durationSeconds > 0 || option.guided
                            ? formatNavDuration(route.durationSeconds, s)
                            : '—',
                        style: theme.textTheme.titleLarge?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    if (isSelected)
                      Icon(Icons.check_circle, size: 16, color: colors.primary),
                  ],
                ),
                Text(
                  formatNavDistance(
                    route.distanceMeters > 0
                        ? route.distanceMeters
                        : option.prepared.totalDistance,
                    s,
                  ),
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colors.onSurfaceVariant,
                  ),
                ),
                if (option.recommended ||
                    option.guided ||
                    route.hasTolls ||
                    route.hasFerries ||
                    route.hasUnpavedRoads)
                  Padding(
                    padding: const EdgeInsets.only(top: 5),
                    child: Wrap(
                      spacing: 5,
                      runSpacing: 4,
                      children: [
                        if (option.recommended)
                          _icon(Icons.star_outline, s.recommendedRoute),
                        if (option.guided)
                          _icon(Icons.navigation_outlined, s.currentRoute),
                        if (route.hasTolls)
                          Tooltip(
                            message: s.routeTollRoads,
                            child: const Text(
                              '₽',
                              style: TextStyle(
                                color: Colors.deepOrange,
                                height: 1.15,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                          ),
                        if (route.hasFerries)
                          _icon(Icons.directions_boat_outlined, s.routeFerries),
                        if (route.hasUnpavedRoads)
                          _icon(Icons.terrain_outlined, s.routeUnpaved),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _icon(IconData icon, String label) =>
      Tooltip(message: label, child: Icon(icon, size: 17));
}
