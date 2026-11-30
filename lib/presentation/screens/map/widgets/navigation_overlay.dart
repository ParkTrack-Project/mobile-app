import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:pointer_interceptor/pointer_interceptor.dart';
import '../../../../core/theme/app_colors.dart';
import '../../../../core/utils/nav_math.dart';
import '../../../../core/localization/app_localizations.dart';
import '../../../providers/navigation_provider.dart';

class NavigationTurnCard extends ConsumerWidget {
  const NavigationTurnCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final nav = ref.watch(navigationProvider);
    if (nav == null) return const SizedBox.shrink();
    return _TurnCard(
      turn: nav.nextTurn,
      isOffRoute: nav.isOffRoute,
      hasArrived: nav.hasArrived,
    );
  }
}

class NavigationBottomBar extends ConsumerWidget {
  const NavigationBottomBar({super.key, required this.onFinish});

  final VoidCallback onFinish;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final nav = ref.watch(navigationProvider);
    if (nav == null) return const SizedBox.shrink();
    return _NavBottomBar(nav: nav, onFinish: onFinish);
  }
}

class NavigationSpeed extends ConsumerWidget {
  const NavigationSpeed({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final speed = ref.watch(navigationProvider.select((nav) => nav?.speedKmh));
    if (speed == null) return const SizedBox.shrink();
    final s = ref.watch(l10nProvider);
    final textColor = speed > 90
        ? Colors.red.shade600
        : Theme.of(context).colorScheme.onSurface;
    return Semantics(
      label: '${speed.round()} ${s.speedLabel}',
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
                  speed.round().toString(),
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
    required this.isOffRoute,
    required this.hasArrived,
  });

  final NavTurn? turn;
  final bool isOffRoute;
  final bool hasArrived;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(l10nProvider);
    final Color bg;
    final IconData icon;
    final String primary;
    final String? secondary;

    if (hasArrived) {
      bg = AppColors.primary;
      icon = Icons.local_parking;
      primary = s.arrival;
      secondary = null;
    } else if (isOffRoute) {
      bg = Colors.orange.shade800;
      icon = Icons.warning_rounded;
      primary = s.recalculating;
      secondary = null;
    } else if (turn != null) {
      final t = turn!;
      bg = AppColors.primary;
      icon = _turnIcon(t.direction);
      primary = _turnLabel(t.direction, s);
      secondary = formatNavDistance(t.distanceMeters, s);
    } else {
      bg = AppColors.primary;
      icon = Icons.arrow_upward_rounded;
      primary = s.straightAhead;
      secondary = null;
    }

    return Material(
      color: bg,
      borderRadius: BorderRadius.circular(18),
      elevation: 3,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 10, 14, 10),
        child: Row(
          children: [
            Icon(icon, color: Colors.white, size: 36),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (secondary != null)
                    Text(
                      secondary,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 21,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  Text(
                    primary,
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: secondary == null ? 17 : 13,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  IconData _turnIcon(TurnDirection d) => switch (d) {
    TurnDirection.left => Icons.turn_left_rounded,
    TurnDirection.slightLeft => Icons.turn_slight_left_rounded,
    TurnDirection.right => Icons.turn_right_rounded,
    TurnDirection.slightRight => Icons.turn_slight_right_rounded,
    TurnDirection.uTurn => Icons.u_turn_left_rounded,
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
  const _NavBottomBar({required this.nav, required this.onFinish});

  final NavigationData nav;
  final VoidCallback onFinish;

  void _confirmFinish(BuildContext context, AppStrings s) {
    showDialog(
      context: context,
      builder: (_) => PointerInterceptor(
        intercepting: kIsWeb,
        child: AlertDialog(
          title: Text(s.finishConfirmTitle),
          content: Text(s.finishConfirmContent),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: Text(s.cancel),
            ),
            FilledButton(
              onPressed: () {
                Navigator.pop(context);
                onFinish();
              },
              child: Text(s.finish),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(l10nProvider);
    final arrival = TimeOfDay.fromDateTime(
      DateTime.now().add(Duration(seconds: nav.remainingSeconds)),
    );
    final time = MaterialLocalizations.of(context).formatTimeOfDay(
      arrival,
      alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(context),
    );
    return Material(
      color: Theme.of(context).colorScheme.surface,
      borderRadius: const BorderRadius.vertical(top: Radius.circular(22)),
      elevation: 6,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 10, 8, 10),
        child: Row(
          children: [
            Expanded(
              child: _StatCell(
                semanticsLabel: s.timeLabel,
                value: formatNavDuration(nav.remainingSeconds, s),
                prominent: true,
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: _StatCell(
                semanticsLabel: s.distanceLabel,
                value: formatNavDistance(nav.remainingMeters, s),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: _StatCell(semanticsLabel: s.arrival, value: time),
            ),
            IconButton(
              onPressed: () => _confirmFinish(context, s),
              icon: const Icon(Icons.close_rounded),
              tooltip: s.finish,
            ),
          ],
        ),
      ),
    );
  }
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
    label: semanticsLabel,
    value: value,
    excludeSemantics: true,
    child: FittedBox(
      fit: BoxFit.scaleDown,
      child: Text(
        value,
        maxLines: 1,
        softWrap: false,
        style: TextStyle(
          color: Theme.of(context).colorScheme.onSurface,
          fontSize: prominent ? 20 : 16,
          fontWeight: prominent ? FontWeight.w800 : FontWeight.w600,
        ),
      ),
    ),
  );
}
