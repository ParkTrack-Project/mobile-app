package com.unact.yandexmapkit;

/** A bounded frame-time interpolation, independent of the camera heading. */
final class NavigationMarkerRoll {
  static final float MAX_ANGLE = (float) Math.toRadians(6);
  private static final long DURATION_NANOS = 240_000_000L;
  private float from, target;
  private long started;

  boolean retarget(float requested, long now) {
    float next = Math.max(-MAX_ANGLE, Math.min(MAX_ANGLE, requested));
    if (next == target) return false;
    from = angle(now);
    target = next;
    started = now;
    return true;
  }

  boolean running(long now) {
    return from != target && now - started < DURATION_NANOS;
  }

  float angle(long now) {
    if (!running(now)) return target;
    float time = Math.max(0, (float) (now - started) / DURATION_NANOS);
    return from + (target - from) * time * time * (3 - 2 * time);
  }

  void reset() {
    from = target = 0;
  }
}
