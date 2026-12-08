import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

class VersionHoldLabel extends StatefulWidget {
  const VersionHoldLabel({
    super.key,
    required this.label,
    required this.onActivated,
  });
  final String label;
  final VoidCallback onActivated;
  @override
  State<VersionHoldLabel> createState() => _VersionHoldLabelState();
}

class _VersionHoldLabelState extends State<VersionHoldLabel> {
  Timer? _timer;
  Offset? _down;
  bool _pressed = false;

  void _start(PointerDownEvent event) {
    _timer?.cancel();
    _down = event.position;
    setState(() => _pressed = true);
    _timer = Timer(const Duration(seconds: 3), () {
      if (!mounted || !_pressed) return;
      HapticFeedback.mediumImpact();
      widget.onActivated();
      _cancel();
    });
  }

  void _move(PointerMoveEvent event) {
    if (_down != null && (event.position - _down!).distance > 12) _cancel();
  }

  void _cancel([PointerEvent? _]) {
    _timer?.cancel();
    _timer = null;
    _down = null;
    if (mounted && _pressed) setState(() => _pressed = false);
  }

  @override
  void dispose() {
    _cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Listener(
    onPointerDown: _start,
    onPointerMove: _move,
    onPointerUp: _cancel,
    onPointerCancel: _cancel,
    child: AnimatedContainer(
      duration: const Duration(milliseconds: 120),
      padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 16),
      decoration: BoxDecoration(
        color: _pressed
            ? Theme.of(context).colorScheme.primary.withValues(alpha: .08)
            : Colors.transparent,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Center(
        child: Text(
          widget.label,
          style: TextStyle(color: Colors.grey.shade500, fontSize: 12),
        ),
      ),
    ),
  );
}
