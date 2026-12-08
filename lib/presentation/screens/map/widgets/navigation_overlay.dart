import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:pointer_interceptor/pointer_interceptor.dart';
import '../../../../core/theme/app_colors.dart';
import '../../../../core/utils/nav_math.dart';
import '../../../../core/localization/app_localizations.dart';
import '../../../providers/navigation_provider.dart';
import 'navigation_lane_strip.dart';

class NavigationTurnCard extends ConsumerWidget {
  const NavigationTurnCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final nav = ref.watch(navigationProvider);
    if (nav == null) return const SizedBox.shrink();
    final card = _TurnCard(
      turn: nav.nextTurn,
      distanceToRouteStart: nav.distanceToRouteStart,
      hasArrived: nav.hasArrived,
    );
    final showLanes =
        nav.laneGuidance.isNotEmpty &&
        !nav.hasArrived &&
        !nav.isOffRoute &&
        !nav.isRecalculating;
    final strings = ref.watch(l10nProvider);
    final status = nav.locationUncertain
        ? null
        : nav.isRecalculating
        ? strings.recalculating
        : nav.rerouteFailed
        ? strings.rerouteFailed
        : nav.isOffRoute
        ? strings.offRoute
        : null;
    if ((status == null && !showLanes) || nav.hasArrived) return card;
    final theme = Theme.of(context);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        card,
        const SizedBox(height: 4),
        if (status != null)
          Semantics(
            liveRegion: true,
            child: Material(
              color: theme.colorScheme.surface,
              borderRadius: BorderRadius.circular(8),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 5,
                ),
                child: Text(status),
              ),
            ),
          )
        else if (showLanes)
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: NavigationLaneStrip(
              lanes: nav.laneGuidance,
              strings: strings,
            ),
          ),
      ],
    );
  }
}

class NavigationBottomBar extends ConsumerWidget {
  const NavigationBottomBar({
    super.key,
    required this.onFinish,
    this.onAlternatives,
  });

  final VoidCallback onFinish;
  final VoidCallback? onAlternatives;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final nav = ref.watch(navigationProvider);
    if (nav == null) return const SizedBox.shrink();
    return _NavBottomBar(
      nav: nav,
      onFinish: onFinish,
      onAlternatives: onAlternatives,
    );
  }
}

class NavigationSpeed extends ConsumerWidget {
  const NavigationSpeed({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final reading = ref.watch(
      navigationProvider.select(
        (nav) => nav == null
            ? null
            : (speed: nav.speedKmh, available: nav.speedAvailable),
      ),
    );
    if (reading == null) return const SizedBox.shrink();
    final speed = reading.available ? reading.speed.round() : null;
    final s = ref.watch(l10nProvider);
    final textColor = (speed ?? 0) > 90
        ? Colors.red.shade600
        : Theme.of(context).colorScheme.onSurface;
    return Semantics(
      label: speed == null ? s.speedUnavailable : '$speed ${s.speedLabel}',
      excludeSemantics: true,
      child: Material(
        elevation: 3,
        shape: const StadiumBorder(),
        color: Theme.of(context).colorScheme.surface,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minWidth: 60, minHeight: 60),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Text(
                  speed?.toString() ?? '—',
                  style: TextStyle(
                    color: textColor,
                    fontSize: 24,
                    fontWeight: FontWeight.w800,
                    height: 1.05,
                  ),
                ),
                Text(
                  s.speedLabel,
                  style: Theme.of(context).textTheme.labelSmall,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

// ─── Turn instruction card ─────────────────────────────────────────────────

class _TurnCard extends ConsumerWidget {
  const _TurnCard({
    required this.turn,
    required this.distanceToRouteStart,
    required this.hasArrived,
  });

  final NavTurn? turn;
  final double? distanceToRouteStart;
  final bool hasArrived;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(l10nProvider);
    final approachDistance = distanceToRouteStart;
    final direction = hasArrived
        ? TurnDirection.arrive
        : turn?.direction ?? TurnDirection.straight;
    final label = approachDistance != null
        ? s.approachRouteStart
        : _turnLabel(direction, s);
    final currentTurn = turn;
    final meters = approachDistance ?? currentTurn?.distanceMeters;
    final distance = hasArrived || meters == null
        ? null
        : formatNavDistance(meters, s);
    final streetName = distance == null ? null : currentTurn?.streetName;

    return Semantics(
      label: streetName == null ? label : '$label, $streetName',
      value: distance,
      excludeSemantics: true,
      child: Material(
        color: AppColors.primary,
        borderRadius: BorderRadius.circular(18),
        elevation: 3,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
          child: Row(
            children: [
              Icon(
                approachDistance != null
                    ? Icons.near_me_outlined
                    : _turnIcon(
                        direction,
                        uTurnRight: currentTurn?.uTurnRight ?? false,
                      ),
                color: Colors.white,
                size: 54,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (distance != null)
                      FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: AlignmentDirectional.centerStart,
                        child: Text(
                          distance,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 32,
                            height: 1.05,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ),
                    if (streetName != null)
                      LayoutBuilder(
                        builder: (context, constraints) {
                          const style = TextStyle(
                            color: Colors.white,
                            fontSize: 15,
                            fontWeight: FontWeight.w600,
                          );
                          final measure = TextPainter(
                            text: TextSpan(text: streetName, style: style),
                            textDirection: Directionality.of(context),
                            textScaler: MediaQuery.textScalerOf(context),
                            maxLines: 2,
                          )..layout(maxWidth: constraints.maxWidth);
                          final fits = !measure.didExceedMaxLines;
                          measure.dispose();
                          return Text(
                            streetName,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: fits ? style : style.copyWith(fontSize: 13),
                          );
                        },
                      ),
                    if (approachDistance != null ||
                        direction == TurnDirection.arrive)
                      Text(
                        label,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 16,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  IconData _turnIcon(TurnDirection d, {required bool uTurnRight}) =>
      switch (d) {
        TurnDirection.left => Icons.turn_left_rounded,
        TurnDirection.slightLeft => Icons.turn_slight_left_rounded,
        TurnDirection.right => Icons.turn_right_rounded,
        TurnDirection.slightRight => Icons.turn_slight_right_rounded,
        TurnDirection.uTurn =>
          uTurnRight ? Icons.u_turn_right_rounded : Icons.u_turn_left_rounded,
        TurnDirection.arrive => Icons.local_parking,
        TurnDirection.straight => Icons.arrow_upward_rounded,
      };

  String _turnLabel(TurnDirection d, AppStrings s) => switch (d) {
    TurnDirection.left => s.turnLeft,
    TurnDirection.slightLeft => s.keepLeft,
    TurnDirection.right => s.turnRight,
    TurnDirection.slightRight => s.keepRight,
    TurnDirection.uTurn => s.uTurn,
    TurnDirection.arrive => s.arrival,
    TurnDirection.straight => s.straightAhead,
  };
}

// ─── Bottom stats bar ──────────────────────────────────────────────────────

class _NavBottomBar extends ConsumerWidget {
  const _NavBottomBar({
    required this.nav,
    required this.onFinish,
    this.onAlternatives,
  });

  final NavigationData nav;
  final VoidCallback onFinish;
  final VoidCallback? onAlternatives;

  double _sessionProgress() {
    return navigationSessionProgress(nav);
  }

  Future<void> _confirmFinish(BuildContext context, AppStrings s) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => PointerInterceptor(
        intercepting: kIsWeb,
        child: Dialog(
          constraints: const BoxConstraints(maxWidth: 360),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(24),
          ),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 20, 20, 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(
                      Icons.flag_outlined,
                      color: Theme.of(dialogContext).colorScheme.primary,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        s.finishConfirmTitle,
                        style: Theme.of(dialogContext).textTheme.titleLarge,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                Wrap(
                  alignment: WrapAlignment.end,
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    FilledButton.tonal(
                      autofocus: true,
                      onPressed: () => Navigator.of(dialogContext).pop(false),
                      child: Text(s.continueNavigation),
                    ),
                    FilledButton(
                      onPressed: () => Navigator.of(dialogContext).pop(true),
                      style: FilledButton.styleFrom(
                        backgroundColor: Theme.of(
                          dialogContext,
                        ).colorScheme.error,
                        foregroundColor: Theme.of(
                          dialogContext,
                        ).colorScheme.onError,
                      ),
                      child: Text(s.finish),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
    if (confirmed == true && context.mounted) onFinish();
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(l10nProvider);
    final colors = Theme.of(context).colorScheme;
    final arrival = TimeOfDay.fromDateTime(
      DateTime.now().add(Duration(seconds: nav.remainingSeconds)),
    );
    final time = MaterialLocalizations.of(context).formatTimeOfDay(
      arrival,
      alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(context),
    );
    const borderRadius = BorderRadius.vertical(top: Radius.circular(22));
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: borderRadius,
        boxShadow: [
          BoxShadow(
            color: colors.shadow.withValues(alpha: 0.14),
            blurRadius: 12,
            offset: const Offset(0, -2),
          ),
        ],
      ),
      child: Material(
        color: colors.surface,
        borderRadius: borderRadius,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 10, 8),
          child: Row(
            children: [
              if (onAlternatives != null) ...[
                IconButton(
                  onPressed: onAlternatives,
                  tooltip: s.routeOptions,
                  icon: const Icon(Icons.alt_route),
                ),
                const SizedBox(width: 4),
              ],
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Wrap(
                      alignment: WrapAlignment.spaceBetween,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      spacing: 12,
                      runSpacing: 4,
                      children: [
                        FittedBox(
                          fit: BoxFit.scaleDown,
                          child: _StatCell(
                            semanticsLabel: s.timeLabel,
                            value: formatNavDuration(nav.remainingSeconds, s),
                            prominent: true,
                          ),
                        ),
                        FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              _StatCell(
                                semanticsLabel: s.distanceLabel,
                                value: formatNavDistance(
                                  nav.remainingMeters,
                                  s,
                                ),
                              ),
                              const Padding(
                                padding: EdgeInsets.symmetric(horizontal: 8),
                                child: ExcludeSemantics(child: Text('•')),
                              ),
                              _StatCell(semanticsLabel: s.arrival, value: time),
                            ],
                          ),
                        ),
                      ],
                    ),
                    if (nav.preparedRoute case final route?
                        when route.totalDistance > 0)
                      Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: RepaintBoundary(
                          child: TweenAnimationBuilder<double>(
                            key: ObjectKey(nav.route),
                            duration: const Duration(milliseconds: 220),
                            tween: Tween(end: _sessionProgress()),
                            builder: (context, progress, _) => CustomPaint(
                              size: const Size.fromHeight(9),
                              painter: _TrafficStrip(
                                runs: route.trafficOverview,
                                total: route.totalDistance,
                                progress: progress,
                                travelledFraction: _sessionProgress(),
                                dark:
                                    Theme.of(context).brightness ==
                                    Brightness.dark,
                                unknown: colors.outlineVariant,
                                arrow: AppColors.primary,
                                arrowBorder: colors.surface,
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              IconButton.filledTonal(
                onPressed: () => _confirmFinish(context, s),
                icon: const Icon(Icons.close_rounded),
                tooltip: s.finish,
                style: IconButton.styleFrom(
                  fixedSize: const Size.square(48),
                  foregroundColor: colors.onSurface,
                  backgroundColor: colors.surfaceContainerHighest,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _TrafficStrip extends CustomPainter {
  const _TrafficStrip({
    required this.runs,
    required this.total,
    required this.progress,
    required this.travelledFraction,
    required this.dark,
    required this.unknown,
    required this.arrow,
    required this.arrowBorder,
  });

  final List<RouteTrafficRun> runs;
  final double total;
  final double progress;
  final double travelledFraction;
  final bool dark;
  final Color unknown;
  final Color arrow;
  final Color arrowBorder;

  @override
  void paint(Canvas canvas, Size size) {
    final bar = Rect.fromLTWH(0, (size.height - 4) / 2, size.width, 4);
    canvas.save();
    canvas.clipRRect(RRect.fromRectAndRadius(bar, const Radius.circular(2)));
    final paint = Paint()..isAntiAlias = false;
    paint.color = unknown;
    canvas.drawRect(bar, paint);
    var left = size.width * travelledFraction;
    for (final run in runs) {
      final right =
          size.width *
          (travelledFraction +
              (1 - travelledFraction) * (1 - run.endRemainingMeters / total));
      paint.color = switch (run.traffic) {
        RouteTraffic.unknown => unknown,
        RouteTraffic.free when !dark => const Color(0xff67b41a),
        RouteTraffic.slow when !dark => const Color(0xffe0b924),
        RouteTraffic.heavy when !dark => const Color(0xffeb6538),
        RouteTraffic.jam ||
        RouteTraffic.standstill when !dark => const Color(0xffb83b2b),
        RouteTraffic.jam => const Color(0xffbd7956),
        _ => Color(run.traffic.colorFor(dark: dark)),
      };
      canvas.drawRect(Rect.fromLTRB(left, bar.top, right, bar.bottom), paint);
      left = right;
    }
    canvas.restore();
    if (size.width < 10) return;
    final x = 5 + progress * (size.width - 10);
    final path = Path()
      ..moveTo(x - 4, .75)
      ..lineTo(x + 4, size.height / 2)
      ..lineTo(x - 4, size.height - .75)
      ..close();
    canvas.drawPath(
      path,
      Paint()
        ..color = arrowBorder
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3
        ..strokeJoin = StrokeJoin.round,
    );
    canvas.drawPath(
      path,
      Paint()
        ..color = arrow
        ..strokeJoin = StrokeJoin.round,
    );
  }

  @override
  bool shouldRepaint(_TrafficStrip oldDelegate) =>
      oldDelegate.runs != runs ||
      oldDelegate.total != total ||
      oldDelegate.progress != progress ||
      oldDelegate.travelledFraction != travelledFraction ||
      oldDelegate.dark != dark ||
      oldDelegate.unknown != unknown ||
      oldDelegate.arrow != arrow ||
      oldDelegate.arrowBorder != arrowBorder;
}

class _StatCell extends StatelessWidget {
  const _StatCell({
    required this.semanticsLabel,
    required this.value,
    this.prominent = false,
  });

  final String semanticsLabel;
  final String value;
  final bool prominent;

  @override
  Widget build(BuildContext context) => Semantics(
    container: true,
    label: semanticsLabel,
    value: value,
    excludeSemantics: true,
    child: Text(
      value,
      maxLines: 1,
      softWrap: false,
      style: TextStyle(
        color: Theme.of(context).colorScheme.onSurface,
        fontSize: prominent ? 26 : 16,
        fontWeight: prominent ? FontWeight.w800 : FontWeight.w600,
      ),
    ),
  );
}
