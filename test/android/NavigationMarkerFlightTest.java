package com.unact.yandexmapkit;

public final class NavigationMarkerFlightTest {
  public static void main(String[] args) {
    NavigationMarkerFlight flight = new NavigationMarkerFlight();
    equal(flight.heightFraction(0, -1), 0);
    equal(flight.heightFraction(0, 0), 0);
    equal(flight.heightFraction(0, 325), .5f);
    equal(flight.heightFraction(0, 650), 1);
    if (flight.land(at(1000), -1)) throw new AssertionError("Startup should cancel before takeoff");
    if (!flight.land(at(1000), 325)) throw new AssertionError("Landing should begin mid-takeoff");
    if (flight.land(at(1100), 575)) throw new AssertionError("Duplicate stop must not restart landing");
    equal(flight.heightFraction(at(1000), 800), .5f);
    equal(flight.heightFraction(at(1300), 800), .25f);
    if (!flight.frontEnabled(at(1599))) throw new AssertionError("front off during descent");
    if (flight.frontEnabled(at(1600))) throw new AssertionError("front on after descent");
    equal(flight.rearFactor(at(1700)), .5f);
    equal(flight.rearFactor(at(1800)), 0);
    if (!flight.finished(at(1800))) throw new AssertionError("landing didn't finish");
    flight.cancel();
    if (flight.finished(at(3000))) throw new AssertionError("disposed landing remained active");
    if (!flight.land(at(3000), 650, false)) throw new AssertionError("unlit landing did not start");
    if (flight.finished(at(3599))) throw new AssertionError("unlit landing ended early");
    if (!flight.finished(at(3600))) throw new AssertionError("unlit landing waited for rear lights");
  }

  private static long at(int milliseconds) {
    return milliseconds * 1_000_000L;
  }

  private static void equal(float actual, float expected) {
    if (actual != expected) throw new AssertionError("Expected " + expected + ", got " + actual);
  }
}
