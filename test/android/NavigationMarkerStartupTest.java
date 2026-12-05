package com.unact.yandexmapkit;

/** Runs with javac/java without Android or MapKit. */
public final class NavigationMarkerStartupTest {
  private static final long VISIBLE_AT = 30_000_000_000L;

  public static void main(String[] args) {
    NavigationMarkerStartup startup = new NavigationMarkerStartup(
        new NavigationMarkerStartup.Timing(500, 833, 1166, 1499, 1832, 2032, 2365));
    startup.begin();
    long session = startup.generation();
    check(!startup.advance(VISIBLE_AT), "no clock before the first visible frame");
    check(startup.firstVisibleFrame(session, VISIBLE_AT), "first frame starts the clock");
    assertFrame(startup, 0, 0, 0, false);
    assertFrame(startup, 499_999, 0, 0, false);
    assertFrame(startup, 500_000, 1, 0, false);
    assertFrame(startup, 832_999, 1, 0, false);
    assertFrame(startup, 833_000, 0, 0, false);
    assertFrame(startup, 1_165_999, 0, 0, false);
    assertFrame(startup, 1_166_000, 1, 0, false);
    startup.begin();
    check(!startup.firstVisibleFrame(session, VISIBLE_AT + 1_200_000_000L),
        "updates during navigation never restart the clock");
    assertFrame(startup, 1_498_999, 1, 0, false);
    assertFrame(startup, 1_499_000, 0, 0, false);
    assertFrame(startup, 1_831_999, 0, 0, false);
    assertFrame(startup, 1_832_000, 0, 0, false);
    assertFrame(startup, 1_932_000, 0, .5f, false);
    assertFrame(startup, 2_032_000, 0, 1, false);
    assertFrame(startup, 2_364_999, 0, 1, false);
    assertFrame(startup, 2_365_000, 0, 1, true);
    startup.begin();
    check(!startup.firstVisibleFrame(session, VISIBLE_AT), "completion stays latched");

    startup.cancel();
    startup.begin();
    long cancelledSession = startup.generation();
    check(startup.firstVisibleFrame(cancelledSession, VISIBLE_AT), "new navigation starts");
    assertFrame(startup, 500_000, 1, 0, false);
    startup.cancel();
    check(!startup.running() && !startup.advance(Long.MAX_VALUE) && startup.amber == 0,
        "cancelling mid-flash clears lighting and stops callbacks");
    startup.begin();
    check(!startup.firstVisibleFrame(cancelledSession, VISIBLE_AT),
        "a prior session cannot start the next session");
    check(startup.firstVisibleFrame(startup.generation(), VISIBLE_AT), "new visible frame starts");
    assertFrame(startup, 0, 0, 0, false);
  }

  private static void assertFrame(NavigationMarkerStartup startup, long micros,
      float amber, float rear, boolean complete) {
    startup.advance(VISIBLE_AT + micros * 1_000);
    check(startup.amber == amber && startup.rear == rear && startup.complete() == complete,
        "unexpected phase at " + micros + " microseconds");
  }

  private static void check(boolean condition, String reason) {
    if (!condition) throw new AssertionError(reason);
  }
}
