import 'package:flutter/material.dart';

import '../../../../core/localization/app_localizations.dart';
import '../../../../core/utils/navigation_lanes.dart';

class NavigationLaneStrip extends StatelessWidget {
  const NavigationLaneStrip({
    super.key,
    required this.lanes,
    required this.strings,
  });

  final List<NavigationLane> lanes;
  final AppStrings strings;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Material(
      elevation: 2,
      color: colors.surface,
      borderRadius: BorderRadius.circular(12),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 3),
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Row(
            textDirection: TextDirection.ltr,
            mainAxisSize: MainAxisSize.min,
            children: [for (final lane in lanes) _lane(lane, colors)],
          ),
        ),
      ),
    );
  }

  Widget _lane(NavigationLane lane, ColorScheme colors) {
    final recommended = lane.use == LaneUse.recommended;
    final color = switch (lane.use) {
      LaneUse.recommended => colors.onPrimaryContainer,
      LaneUse.permitted => colors.onSurface,
      LaneUse.other => colors.onSurfaceVariant.withValues(alpha: .65),
    };
    final label = switch (lane.use) {
      LaneUse.recommended => strings.recommendedLane,
      LaneUse.permitted => strings.permittedLane,
      LaneUse.other => strings.otherLane,
    };
    return Semantics(
      label: label,
      value: lane.directions.map(_directionLabel).toSet().join(', '),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: recommended ? colors.primaryContainer : null,
          borderRadius: BorderRadius.circular(8),
        ),
        child: CustomPaint(
          size: const Size(27, 27),
          painter: _LaneGlyph(lane.directions, color),
        ),
      ),
    );
  }

  String _directionLabel(LaneDirection direction) => switch (direction) {
    LaneDirection.left || LaneDirection.sharpLeft => strings.turnLeft,
    LaneDirection.right || LaneDirection.sharpRight => strings.turnRight,
    LaneDirection.slightLeft => strings.keepLeft,
    LaneDirection.slightRight => strings.keepRight,
    LaneDirection.straight => strings.straightAhead,
    LaneDirection.uTurn ||
    LaneDirection.uTurnLeft ||
    LaneDirection.uTurnRight => strings.uTurn,
  };
}

class _LaneGlyph extends CustomPainter {
  const _LaneGlyph(this.directions, this.color);

  final List<LaneDirection> directions;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.translate(1.5, 1.5);
    final paint = Paint()
      ..color = color
      ..strokeWidth = 1.7
      ..strokeJoin = StrokeJoin.round
      ..strokeCap = StrokeCap.round
      ..style = PaintingStyle.stroke;
    canvas.drawLine(const Offset(12, 22), const Offset(12, 15), paint);
    for (final direction in directions) {
      final (approach, end) = switch (direction) {
        LaneDirection.straight => (const Offset(12, 15), const Offset(12, 3)),
        LaneDirection.left => (const Offset(12, 11), const Offset(3, 11)),
        LaneDirection.right => (const Offset(12, 11), const Offset(21, 11)),
        LaneDirection.slightLeft => (const Offset(12, 15), const Offset(5, 5)),
        LaneDirection.slightRight => (
          const Offset(12, 15),
          const Offset(19, 5),
        ),
        LaneDirection.sharpLeft => (const Offset(12, 12), const Offset(4, 17)),
        LaneDirection.sharpRight => (
          const Offset(12, 12),
          const Offset(20, 17),
        ),
        LaneDirection.uTurnLeft => (const Offset(5, 10), const Offset(5, 17)),
        LaneDirection.uTurnRight => (
          const Offset(19, 10),
          const Offset(19, 17),
        ),
        LaneDirection.uTurn => (const Offset(5, 9), const Offset(8, 15)),
      };
      final stem = Path()..moveTo(12, 15);
      if (direction == LaneDirection.uTurnLeft ||
          direction == LaneDirection.uTurnRight ||
          direction == LaneDirection.uTurn) {
        stem.cubicTo(12, 4, approach.dx, 4, approach.dx, approach.dy);
      } else {
        stem.lineTo(approach.dx, approach.dy);
      }
      stem.lineTo(end.dx, end.dy);
      canvas.drawPath(stem, paint);
      final delta = end - approach;
      final unit = delta / delta.distance;
      final base = end - unit * 3.4;
      final side = Offset(-unit.dy, unit.dx) * 2.9;
      canvas.drawLine(base + side, end, paint);
      canvas.drawLine(end, base - side, paint);
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_LaneGlyph oldDelegate) =>
      color != oldDelegate.color ||
      !identical(directions, oldDelegate.directions);
}
