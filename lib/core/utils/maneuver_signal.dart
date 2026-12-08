import 'nav_math.dart';

typedef SignalCommand = ({int decision, String side});

({bool amberOn, Duration timeToNextPhase}) maneuverSignalBlinkPhase(
  Duration elapsed,
) {
  // 90 flashes per minute have three half-cycles per second.
  const phasesPerSecond = 3;
  const microsPerSecond = Duration.microsecondsPerSecond;
  final elapsedMicros = elapsed.inMicroseconds;
  final phase = elapsedMicros * phasesPerSecond ~/ microsPerSecond;
  final nextPhaseMicros =
      ((phase + 1) * microsPerSecond + phasesPerSecond - 1) ~/ phasesPerSecond;
  return (
    amberOn: phase.isEven,
    timeToNextPhase: Duration(microseconds: nextPhaseMicros - elapsedMicros),
  );
}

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
