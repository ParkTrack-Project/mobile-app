package com.unact.yandexmapkit;

import com.yandex.mapkit.ScreenPoint;
import com.yandex.mapkit.geometry.Point;
import com.yandex.mapkit.map.CameraPosition;
import com.yandex.mapkit.map.MapWindow;

/** Local projective map from east, north and elevation to a marker-sized clip space. */
final class NavigationMarkerProjection {
  private NavigationMarkerProjection() {}

  static float[] matrix(MapWindow window, CameraPosition camera, Point position,
      ScreenPoint anchor, float density, float bodyLength, int cropSize) {
    double latitude = position.getLatitude();
    double longitude = position.getLongitude();
    // Sample roughly one marker width either side. Use symmetric Mercator samples
    // so midpoint displacement measures perspective, including current focus padding.
    double step = 360 * bodyLength / (256 * Math.pow(2, camera.getZoom()));
    double mercator = Math.log(Math.tan(Math.PI / 4 + Math.toRadians(latitude) / 2));
    double delta = Math.toRadians(step);
    ScreenPoint east = window.worldToScreen(new Point(latitude, wrap(longitude + step)));
    ScreenPoint west = window.worldToScreen(new Point(latitude, wrap(longitude - step)));
    ScreenPoint north = window.worldToScreen(new Point(inverseMercator(mercator + delta), longitude));
    ScreenPoint south = window.worldToScreen(new Point(inverseMercator(mercator - delta), longitude));
    if (east == null || west == null || north == null || south == null) return null;

    double azimuth = Math.toRadians(camera.getAzimuth());
    double tilt = Math.toRadians(camera.getTilt());
    float width = window.width();
    float height = window.height();
    return matrix(anchor, east, west, north, south, width, height, azimuth, tilt,
        bodyLength * density, cropSize);
  }

  static float[] matrix(ScreenPoint anchor, ScreenPoint east, ScreenPoint west, ScreenPoint north,
      ScreenPoint south, float width, float height, double azimuth, double tilt, float length,
      int cropSize) {
    double[] e = axis(anchor, east, west);
    double[] n = axis(anchor, north, south);
    if (e == null || n == null) return null;

    double centerX = anchor.getX() - width / 2;
    double centerY = anchor.getY() - height / 2;
    // Undo perspective from the optical center to recover the untilted screen scale.
    double pixels = Math.hypot(e[0] + centerX * e[2], n[0] + centerX * n[2]);
    if (pixels < 1e-4 || !Double.isFinite(pixels)) return null;

    double forwardDepth = Math.sin(azimuth) * e[2] + Math.cos(azimuth) * n[2];
    double estimatedFocal = Math.max(width, height) * 0.95;
    if (Math.sin(tilt) > .05 && forwardDepth > 1e-5) {
      estimatedFocal = pixels * Math.sin(tilt) / forwardDepth;
    }
    double focal = Math.max(height * .35, Math.min(estimatedFocal, Math.max(height, width) * 4));
    double elevationDepth = -pixels * Math.cos(tilt) / focal;
    double[] up = {-centerX * elevationDepth, -pixels * Math.sin(tilt) -
        centerY * elevationDepth, elevationDepth};

    double scale = length / pixels;
    double screen = 2 * scale / cropSize;
    return new float[] {
      (float) (e[0] * screen), (float) (-e[1] * screen), (float) (e[2] * scale), (float) (e[2] * scale),
      (float) (n[0] * screen), (float) (-n[1] * screen), (float) (n[2] * scale), (float) (n[2] * scale),
      (float) (up[0] * screen), (float) (-up[1] * screen), (float) (up[2] * scale), (float) (up[2] * scale),
      0, 0, 0, 1
    };
  }

  // Fit p(t) = a*t / (1 + w*t) using its two symmetric samples.
  private static double[] axis(ScreenPoint origin, ScreenPoint positive, ScreenPoint negative) {
    double x = positive.getX() - origin.getX(), y = positive.getY() - origin.getY();
    double bx = negative.getX() - origin.getX(), by = negative.getY() - origin.getY();
    double dx = x - bx, dy = y - by;
    double span = dx * dx + dy * dy;
    if (!Double.isFinite(span) || span < .0001) return null;
    double depth = -(dx * (x + bx) + dy * (y + by)) / span;
    if (Math.abs(depth) >= 1) return null;
    return new double[] {x * (1 + depth), y * (1 + depth), depth};
  }

  private static double inverseMercator(double value) {
    return Math.toDegrees(2 * Math.atan(Math.exp(value)) - Math.PI / 2);
  }

  private static double wrap(double longitude) {
    return (longitude + 540) % 360 - 180;
  }
}
