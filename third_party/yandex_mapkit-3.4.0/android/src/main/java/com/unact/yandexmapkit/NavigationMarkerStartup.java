package com.unact.yandexmapkit;

/** Evaluates one startup sequence from the first composited marker frame. */
final class NavigationMarkerStartup {
  private static final long NOT_VISIBLE = Long.MIN_VALUE;

  static final class Timing {
    final int firstFlash, firstOff, secondFlash, secondOff, rearStart, rearFull, end;

    Timing(int firstFlash, int firstOff, int secondFlash, int secondOff,
        int rearStart, int rearFull, int end) {
      this.firstFlash = firstFlash;
      this.firstOff = firstOff;
      this.secondFlash = secondFlash;
      this.secondOff = secondOff;
      this.rearStart = rearStart;
      this.rearFull = rearFull;
      this.end = end;
    }
  }

  private final Timing timing;
  private long generation;
  private long visibleAt = NOT_VISIBLE;
  private boolean active;
  private boolean complete;
  float rear;
  float amber;

  NavigationMarkerStartup(Timing timing) {
    this.timing = timing;
  }

  long generation() {
    return generation;
  }

  void begin() {
    if (active) return;
    generation++;
    active = true;
    complete = false;
    visibleAt = NOT_VISIBLE;
    rear = amber = 0;
  }

  void cancel() {
    active = false;
    generation++;
    visibleAt = NOT_VISIBLE;
    complete = false;
    rear = amber = 0;
  }

  boolean waitingForVisibility() {
    return active && visibleAt == NOT_VISIBLE;
  }

  boolean firstVisibleFrame(long session, long now) {
    if (session != generation || !waitingForVisibility()) return false;
    visibleAt = now;
    return true;
  }

  boolean running() {
    return active && visibleAt != NOT_VISIBLE && !complete;
  }

  boolean complete() {
    return complete;
  }

  double takeoffElapsed(long now) {
    return visibleAt == NOT_VISIBLE ? -1 : (now - visibleAt) / 1_000_000.0 - timing.end;
  }

  /** Returns whether the lighting uniforms need updating. */
  boolean advance(long now) {
    if (!running()) return false;
    double ms = (now - visibleAt) / 1_000_000.0;
    complete = ms >= timing.end;
    float nextAmber = (ms >= timing.firstFlash && ms < timing.firstOff) ||
        (ms >= timing.secondFlash && ms < timing.secondOff) ? 1 : 0;
    float nextRear = (float) Math.max(0, Math.min(1,
        (ms - timing.rearStart) / (timing.rearFull - timing.rearStart)));
    boolean changed = nextAmber != amber || nextRear != rear || complete;
    amber = nextAmber;
    rear = nextRear;
    return changed;
  }
}
