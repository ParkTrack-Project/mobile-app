package com.unact.yandexmapkit;

import java.io.DataInputStream;
import java.lang.reflect.Constructor;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.Map;

/** Runs with javac/java and android.jar without starting Android or MapKit. */
public final class NavigationMarkerSignalTest {
  public static void main(String[] args) throws Exception {
    Constructor<NavigationMarkerModel> constructor =
        NavigationMarkerModel.class.getDeclaredConstructor(DataInputStream.class);
    constructor.setAccessible(true);
    try (DataInputStream asset = new DataInputStream(Files.newInputStream(Path.of(args[0])))) {
      NavigationMarkerModel model = constructor.newInstance(asset);
      checkSignal(model, -1, "Left");
      checkSignal(model, 1, "Right");
    }
  }

  private static void checkSignal(NavigationMarkerModel model, int side, String lamp) {
    String amber = "turnSignal" + lamp + "Intensity";
    var on = new NavigationMarkerModel.VisualState(model, null,
        Map.of("turnSignalSide", side, amber, 1));
    check(on, side < 0 ? 0 : 1, side > 0 ? 0 : 1, side < 0 ? 1 : 0, side > 0 ? 1 : 0);

    var off = new NavigationMarkerModel.VisualState(model, on, Map.of(amber, 0));
    var braking = new NavigationMarkerModel.VisualState(model, off, Map.of("brakeIntensity", 1));
    check(braking, side < 0 ? 0 : 1, side > 0 ? 0 : 1, 0, 0);
    if (braking.brake != 1) throw new AssertionError("Braking should remain active");

    var cancelled = new NavigationMarkerModel.VisualState(model, braking, Map.of("turnSignalSide", 0));
    check(cancelled, 1, 1, 0, 0);
  }

  private static void check(NavigationMarkerModel.VisualState state,
      float redLeft, float redRight, float amberLeft, float amberRight) {
    if (state.rearLeft != redLeft || state.rearRight != redRight ||
        state.turnLeft != amberLeft || state.turnRight != amberRight) {
      throw new AssertionError("Expected red " + redLeft + "/" + redRight + " and amber " +
          amberLeft + "/" + amberRight + ", got red " + state.rearLeft + "/" + state.rearRight +
          " and amber " + state.turnLeft + "/" + state.turnRight);
    }
  }
}
