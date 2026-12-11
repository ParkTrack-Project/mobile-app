package com.unact.yandexmapkit;

/** Frame-time elevation and lighting overrides for the marker's departure and arrival. */
final class NavigationMarkerFlight {
  static final int TAKEOFF_MS = 650;
  static final int LANDING_MS = 600;
  static final int REAR_FADE_MS = 200;
  private static final long NOT_LANDING = Long.MIN_VALUE;
  private long landingAt = NOT_LANDING;
  private float landingHeight;
  private int fadeDuration;

  boolean landing() {
    return landingAt != NOT_LANDING;
  }

  boolean land(long now, double takeoffElapsed) {
    return land(now, takeoffElapsed, true);
  }

  boolean land(long now, double takeoffElapsed, boolean lightsEnabled) {
    if (landing() || takeoffElapsed < 0) return false;
    landingHeight = heightFraction(now, takeoffElapsed);
    landingAt = now;
    fadeDuration = lightsEnabled ? REAR_FADE_MS : 0;
    return true;
  }

  void cancel() {
    landingAt = NOT_LANDING;
  }

  boolean finished(long now) {
    return landing() && landingElapsed(now) >= LANDING_MS + fadeDuration;
  }

  boolean running(long now, double takeoffElapsed) {
    return landing() ? !finished(now) : takeoffElapsed >= 0 && takeoffElapsed < TAKEOFF_MS;
  }

  float heightFraction(long now, double takeoffElapsed) {
    return landing()
        ? landingHeight * (1 - ease(landingElapsed(now) / LANDING_MS))
        : ease(takeoffElapsed / TAKEOFF_MS);
  }

  boolean frontEnabled(long now) {
    return !landing() || landingElapsed(now) < LANDING_MS;
  }

  float rearFactor(long now) {
    return landing() ? 1 - ease((landingElapsed(now) - LANDING_MS) / REAR_FADE_MS) : 1;
  }

  private double landingElapsed(long now) {
    return (now - landingAt) / 1_000_000.0;
  }

  private static float ease(double input) {
    double value = Math.max(0, Math.min(1, input));
    return (float) (value * value * (3 - 2 * value));
  }
}
