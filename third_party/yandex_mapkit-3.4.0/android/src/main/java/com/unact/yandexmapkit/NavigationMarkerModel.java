package com.unact.yandexmapkit;

import android.content.Context;

import java.io.BufferedInputStream;
import java.io.DataInputStream;
import java.io.IOException;
import java.nio.ByteBuffer;
import java.nio.ByteOrder;
import java.nio.FloatBuffer;
import java.nio.ShortBuffer;
import java.util.Map;

/** Camera-independent inputs exported from ParkTrack's procedural Web marker. */
final class NavigationMarkerModel {
  private static NavigationMarkerModel shared;

  static synchronized NavigationMarkerModel load(Context context) throws IOException {
    if (shared == null) {
      try (DataInputStream data = new DataInputStream(new BufferedInputStream(
          context.getAssets().open("parktrack_marker.bin")))) {
        shared = new NavigationMarkerModel(data);
      }
    }
    return shared;
  }

  private static final class Control {
    final String name;
    final float initial, lower, upper;

    Control(DataInputStream data) throws IOException {
      name = data.readUTF();
      initial = data.readFloat();
      lower = data.readFloat();
      upper = data.readFloat();
    }
  }

  /** Immutable snapshot shared between the map and render threads. */
  static final class VisualState {
    final float[] values;
    final float hover, radius, softness, shadowOpacity, pitch, roll, front, internal, rearLeft, rearRight,
        turnLeft, turnRight, brake, headlightReach, bodyScale, groundLightScale;
    final int turnSide;

    VisualState(NavigationMarkerModel model, VisualState previous, Map<?, ?> update) {
      values = new float[model.controls.length];
      for (int i = 0; i < values.length; i++) {
        Control control = model.controls[i];
        Object value = update.get(control.name);
        float candidate = value instanceof Number ? ((Number) value).floatValue() : Float.NaN;
        values[i] = Float.isFinite(candidate)
            ? Math.max(control.lower, Math.min(control.upper, candidate))
            : previous == null ? control.initial : previous.values[i];
      }
      hover = value(model, "hoverHeight");
      bodyScale = value(model, "bodyScale");
      groundLightScale = value(model, "groundLightScale");
      radius = value(model, "shadowRadius");
      softness = value(model, "shadowSoftness");
      shadowOpacity = value(model, "shadowOpacity");
      pitch = value(model, "bodyPitch");
      roll = value(model, "bodyRoll");
      front = value(model, "frontLightIntensity");
      internal = value(model, "internalLightIntensity");
      final Object side = update.get("turnSignalSide");
      turnSide = side instanceof Number ? Integer.signum(((Number) side).intValue())
          : previous == null ? 0 : previous.turnSide;
      rearLeft = turnSide < 0 ? 0 : value(model, "rearLightLeftIntensity");
      rearRight = turnSide > 0 ? 0 : value(model, "rearLightRightIntensity");
      turnLeft = value(model, "turnSignalLeftIntensity");
      turnRight = value(model, "turnSignalRightIntensity");
      brake = value(model, "brakeIntensity");
      headlightReach = value(model, "headlightReach");
    }

    private float value(NavigationMarkerModel model, String name) {
      for (int i = 0; i < values.length; i++) {
        if (model.controls[i].name.equals(name)) return values[i];
      }
      throw new IllegalStateException("Missing navigation marker control " + name);
    }
  }

  static final class Part {
    static final int STRIDE = 8 * Float.BYTES;
    final int kind, control;
    final boolean attached;
    final FloatBuffer vertices;
    final ShortBuffer indices;

    Part(DataInputStream data) throws IOException {
      kind = data.readInt();
      control = data.readInt();
      attached = data.readInt() != 0;
      vertices = ByteBuffer.allocateDirect(data.readInt() * STRIDE)
          .order(ByteOrder.nativeOrder()).asFloatBuffer();
      for (int i = 0; i < vertices.capacity(); i++) vertices.put(i, data.readFloat());
      indices = ByteBuffer.allocateDirect(data.readInt() * Short.BYTES)
          .order(ByteOrder.nativeOrder()).asShortBuffer();
      for (int i = 0; i < indices.capacity(); i++) indices.put(i, data.readShort());
    }
  }

  final String vertexSource, fragmentSource;
  final Part[] parts;
  final Part body;
  final NavigationMarkerStartup.Timing startupTiming;
  final float[][] bodyBounds = new float[2][3];
  private final Control[] controls;
  private final float[] zooms, lengths;

  private NavigationMarkerModel(DataInputStream data) throws IOException {
    if (data.readInt() != 2) throw new IOException("Unknown marker resource version");
    vertexSource = data.readUTF();
    fragmentSource = data.readUTF();
    controls = new Control[data.readInt()];
    for (int i = 0; i < controls.length; i++) controls[i] = new Control(data);
    zooms = new float[data.readInt()];
    lengths = new float[zooms.length];
    for (int i = 0; i < zooms.length; i++) {
      zooms[i] = data.readFloat();
      lengths[i] = data.readFloat();
    }
    startupTiming = new NavigationMarkerStartup.Timing(data.readInt(), data.readInt(),
        data.readInt(), data.readInt(), data.readInt(), data.readInt(), data.readInt());
    for (float[] bound : bodyBounds) {
      for (int i = 0; i < bound.length; i++) bound[i] = data.readFloat();
    }
    parts = new Part[data.readInt()];
    Part bodyPart = null;
    for (int i = 0; i < parts.length; i++) {
      parts[i] = new Part(data);
      if (parts[i].kind == 0) bodyPart = parts[i];
    }
    if (bodyPart == null) throw new IOException("Navigation marker body is missing");
    body = bodyPart;
  }

  float length(float zoom) {
    for (int i = 1; i < zooms.length; i++) {
      if (zoom <= zooms[i]) {
        float t = Math.max(0, (zoom - zooms[i - 1]) / (zooms[i] - zooms[i - 1]));
        return lengths[i - 1] + t * (lengths[i] - lengths[i - 1]);
      }
    }
    return lengths[lengths.length - 1];
  }
}
