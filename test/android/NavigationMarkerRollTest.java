package com.unact.yandexmapkit;

public final class NavigationMarkerRollTest {
  public static void main(String[] args) {
    NavigationMarkerRoll roll = new NavigationMarkerRoll();
    roll.retarget(-1, 0);
    check(roll.angle(0), 0);
    check(roll.angle(at(120)), -NavigationMarkerRoll.MAX_ANGLE / 2);
    check(roll.angle(at(240)), -NavigationMarkerRoll.MAX_ANGLE);
    roll.retarget(0, at(240));
    check(roll.angle(at(360)), -NavigationMarkerRoll.MAX_ANGLE / 2);
    roll.retarget(0, at(360));
    check(roll.angle(at(480)), 0);
    roll.retarget(1, at(500));
    roll.reset();
    check(roll.angle(at(600)), 0);
  }

  private static long at(int milliseconds) {
    return milliseconds * 1_000_000L;
  }

  private static void check(float actual, float expected) {
    if (Math.abs(actual - expected) > 1e-5f) {
      throw new AssertionError("Expected " + expected + ", got " + actual);
    }
  }
}
