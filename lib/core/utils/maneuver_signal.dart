import 'nav_math.dart';

typedef SignalCommand = ({int decision, String side});

SignalCommand? maneuverSignalFor(
  NavTurn? turn,
  int decision, {
  SignalCommand? previous,
}) {
  if (turn == null) return null;
  final side = switch (turn.direction) {
    TurnDirection.left || TurnDirection.slightLeft => 'left',
    TurnDirection.right || TurnDirection.slightRight => 'right',
    TurnDirection.uTurn => turn.uTurnRight ? 'right' : 'left',
    _ => null,
  };
  if (side == null ||
      !turn.distanceMeters.isFinite ||
      turn.distanceMeters < 0) {
    return null;
  }
  if (previous?.decision == decision && previous?.side == side) return previous;
  return turn.distanceMeters <= 100 ? (decision: decision, side: side) : null;
}
