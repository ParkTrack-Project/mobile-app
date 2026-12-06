import 'dart:math' as math;
import 'dart:ui';

/// One exterior contour in map pixels, with its tip at the origin.
class ManeuverSilhouette {
  ManeuverSilhouette._(this.exterior, this._outlineWidth)
    : _polygon = (Path()..addPolygon(exterior, true));

  final List<Offset> exterior;
  final double _outlineWidth;
  final Path _polygon;

  bool overlaps(ManeuverSilhouette other, Offset otherOrigin) {
    final clearance = (_outlineWidth + other._outlineWidth) / 2;
    if (!_polygon
        .getBounds()
        .inflate(clearance)
        .overlaps(other._polygon.getBounds().shift(otherOrigin))) {
      return false;
    }
    final translated = [
      for (final point in other.exterior) point + otherOrigin,
    ];
    if (_polygon.contains(translated.first) ||
        other._polygon.contains(exterior.first - otherOrigin)) {
      return true;
    }
    return _ringsTouch(exterior, translated, clearance * clearance);
  }

  static ManeuverSilhouette? build({
    required List<Offset> route,
    required Offset direction,
    required double shaftWidth,
    required double headWidth,
    required double headLength,
    required double outlineWidth,
    required double turnRadius,
    required double minimumLength,
    required double maximumLength,
  }) {
    final base = -direction * headLength;
    final normal = Offset(-direction.dy, direction.dx);
    final clearance = shaftWidth / 2 + outlineWidth / 2;
    final headBounds = Rect.fromLTRB(
      -headLength - clearance,
      -headWidth / 2 - clearance,
      clearance,
      headWidth / 2 + clearance,
    );
    // The input ends before the straight shaft that leads into the head.
    // Reject earlier portions of the sweep that could intrude into the head.
    final headCorners = [
      headBounds.topLeft,
      headBounds.topRight,
      headBounds.bottomRight,
      headBounds.bottomLeft,
    ];
    Offset? previous;
    for (final point in route) {
      final local = Offset(
        point.dx * direction.dx + point.dy * direction.dy,
        point.dx * normal.dx + point.dy * normal.dy,
      );
      if (headBounds.contains(local) ||
          (previous != null &&
              Rect.fromPoints(
                previous,
                local,
              ).inflate(0.001).overlaps(headBounds) &&
              _ringsTouch([previous, local], headCorners, 0))) {
        return null;
      }
      previous = local;
    }
    final centerline = <Offset>[];
    for (final point in [...route, base]) {
      if (centerline.isEmpty || (centerline.last - point).distance > 0.05) {
        centerline.add(point);
      }
    }
    if (centerline.length < 2) return null;

    final rounded = _smooth(centerline, turnRadius);
    var length = shaftWidth / 2 + headLength;
    for (var i = 1; i < rounded.length; i++) {
      length += (rounded[i] - rounded[i - 1]).distance;
    }
    if (length < minimumLength || length > maximumLength) return null;
    final shaft = _sweep(rounded, shaftWidth / 2);
    if (shaft.contains(Offset.zero)) return null;
    final head = Path()
      ..addPolygon([
        base - normal * (headWidth / 2),
        Offset.zero,
        base + normal * (headWidth / 2),
      ], true);
    // The swept shaft can enclose a tiny island on a tight loop. Only the
    // exterior boundary of the connected union belongs in the map polygon.
    final exterior = <Offset>[];
    var largestArea = 0.0;
    try {
      final union = Path.combine(PathOperation.union, shaft, head);
      for (final contour in union.computeMetrics(forceClosed: true)) {
        final points = _sampleContour(contour);
        final area = _signedArea(points);
        if (area.abs() > largestArea) {
          largestArea = area.abs();
          exterior
            ..clear()
            ..addAll(area > 0 ? points : points.reversed);
        }
      }
    } catch (_) {
      // Let the caller try a different outgoing anchor when the renderer
      // cannot combine a tightly overlapping shaft and head.
      return null;
    }
    if (exterior.length < 3) return null;
    var tipIndex = -1;
    var tipError = 0.0001;
    for (var i = 0; i < exterior.length; i++) {
      final error = exterior[i].distanceSquared;
      if (error < tipError) {
        tipIndex = i;
        tipError = error;
      }
    }
    if (tipIndex < 0) return null;
    // Keep the tip on the exit tangent after subpixel contour sampling.
    exterior[tipIndex] = Offset.zero;
    return ManeuverSilhouette._(List.unmodifiable(exterior), outlineWidth);
  }
}

// Overlapping strips and disks form a round sweep under the non-zero winding
// rule. The head covers the forward half of the final disk.
Path _sweep(List<Offset> centerline, double radius) {
  final path = Path();
  for (var i = 0; i < centerline.length - 1; i++) {
    final start = centerline[i];
    final end = centerline[i + 1];
    final delta = end - start;
    final length = delta.distance;
    if (length < 0.001) continue;
    final normal = Offset(-delta.dy, delta.dx) * (radius / length);
    path.addPolygon([
      start - normal,
      end - normal,
      end + normal,
      start + normal,
    ], true);
    path.addOval(Rect.fromCircle(center: start, radius: radius));
  }
  path.addOval(Rect.fromCircle(center: centerline.last, radius: radius));
  return path;
}

bool _ringsTouch(List<Offset> first, List<Offset> second, double limit) {
  for (var i = 0; i < first.length; i++) {
    final a = first[i];
    final ab = first[(i + 1) % first.length] - a;
    for (var j = 0; j < second.length; j++) {
      final c = second[j];
      final cd = second[(j + 1) % second.length] - c;
      final delta = c - a;
      final cross = _cross(ab, cd);
      if (cross != 0) {
        final t = _cross(delta, cd) / cross;
        final u = _cross(delta, ab) / cross;
        if (t >= 0 && t <= 1 && u >= 0 && u <= 1) return true;
      }
      // For disjoint segments, one of the closest points is an endpoint.
      if (_distanceToSegmentSquared(delta, ab) <= limit ||
          _distanceToSegmentSquared(-delta, cd) <= limit) {
        return true;
      }
    }
  }
  return false;
}

double _distanceToSegmentSquared(Offset delta, Offset edge) {
  final lengthSquared = edge.distanceSquared;
  if (lengthSquared == 0) return delta.distanceSquared;
  final projection = (delta.dx * edge.dx + delta.dy * edge.dy) / lengthSquared;
  return (delta - edge * projection.clamp(0.0, 1.0)).distanceSquared;
}

List<Offset> _smooth(List<Offset> points, double radius) {
  final result = <Offset>[points.first];
  for (var i = 1; i < points.length - 1; i++) {
    final vertex = points[i];
    final back = points[i - 1] - vertex;
    final forward = points[i + 1] - vertex;
    final trim = math.min(
      radius,
      math.min(back.distance, forward.distance) * 0.45,
    );
    final start = vertex + back * (trim / back.distance);
    final end = vertex + forward * (trim / forward.distance);
    // A quadratic's deviation from each chord decreases with the square of
    // the subdivision count. Keep the error below a tenth of a map pixel
    // without feeding CanvasKit overlapping circles along nearly straight roads.
    final curvature = (start - vertex * 2 + end).distance;
    final steps = math.sqrt(curvature / 0.4).ceil().clamp(1, 8);
    for (var sample = 0; sample <= steps; sample++) {
      final t = sample / steps;
      final u = 1 - t;
      result.add(start * (u * u) + vertex * (2 * u * t) + end * (t * t));
    }
  }
  return [...result, points.last];
}

double _cross(Offset a, Offset b) => a.dx * b.dy - a.dy * b.dx;

double _signedArea(List<Offset> points) {
  var twiceArea = 0.0;
  for (var i = 0; i < points.length; i++) {
    twiceArea += _cross(points[i], points[(i + 1) % points.length]);
  }
  return twiceArea / 2;
}

List<Offset> _sampleContour(PathMetric contour) {
  // Sample curves at a subpixel interval. At sharp corners recover the
  // intersection of the adjacent tangents, including the exact arrow tip.
  final count = (contour.length / 0.35).ceil();
  if (count < 3) return const [];
  final samples = [
    for (var i = 0; i < count; i++)
      contour.getTangentForOffset(contour.length * i / count)!,
  ];
  final ring = <Offset>[];
  void append(Offset point) {
    if (ring.isEmpty || (point - ring.last).distance > 0.005) ring.add(point);
  }

  for (var i = 0; i < count; i++) {
    final a = samples[i];
    final b = samples[(i + 1) % count];
    append(a.position);
    final cross = _cross(a.vector, b.vector);
    if (cross.abs() < 0.2) continue;
    final delta = b.position - a.position;
    final forward = _cross(delta, b.vector) / cross;
    final backward = _cross(a.vector, delta) / cross;
    if (forward >= 0 && backward >= 0 && forward + backward < 0.6) {
      append(a.position + a.vector * forward);
    }
  }
  if ((ring.first - ring.last).distance < 0.005) ring.removeLast();

  // Discard redundant samples along straight edges without flattening curves.
  return [
    for (var i = 0; i < ring.length; i++)
      if (_cross(
            ring[i] - ring[(i - 1 + ring.length) % ring.length],
            ring[(i + 1) % ring.length] - ring[i],
          ).abs() >
          0.00005)
        ring[i],
  ];
}
