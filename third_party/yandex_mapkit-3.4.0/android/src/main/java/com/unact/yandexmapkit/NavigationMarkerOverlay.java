package com.unact.yandexmapkit;

import android.content.Context;
import android.graphics.SurfaceTexture;
import android.view.Display;
import android.view.MotionEvent;
import android.view.TextureView;
import android.view.View;
import android.view.ViewTreeObserver;

import com.yandex.mapkit.ScreenPoint;
import com.yandex.mapkit.geometry.Point;
import com.yandex.mapkit.map.CameraPosition;
import com.yandex.mapkit.map.MapWindow;
import com.yandex.mapkit.mapview.MapView;

import java.io.IOException;
import java.nio.FloatBuffer;
import java.util.Arrays;
import java.util.Collections;
import java.util.HashMap;
import java.util.Map;

/** Touch-through overlay colocated with the MapKit view, in physical screen pixels. */
final class NavigationMarkerOverlay extends TextureView implements TextureView.SurfaceTextureListener {
  private static final int CROP_DP = 256;
  private static final int ANCHOR_HISTORY_SIZE = 32;
  private static final long MAX_FRAME_AGE_NANOS = 500_000_000L;
  private static final long BRAKE_TRANSITION_NANOS = 220_000_000L;
  private static final long REACH_TRANSITION_NANOS = 320_000_000L;
  final int cropSize;
  private final float density;
  private final MapWindow window;
  private final TextureView mapTexture;
  private final NavigationMarkerModel model;
  private final NavigationMarkerStartup startup;
  private final NavigationMarkerFlight flight = new NavigationMarkerFlight();
  private final NavigationMarkerRoll navigationRoll = new NavigationMarkerRoll();
  private static final Map<String, Number> LIGHTS_OFF = new HashMap<>();
  static {
    LIGHTS_OFF.put("frontLightIntensity", 0);
    LIGHTS_OFF.put("internalLightIntensity", 0);
    LIGHTS_OFF.put("rearLightLeftIntensity", 0);
    LIGHTS_OFF.put("rearLightRightIntensity", 0);
    LIGHTS_OFF.put("turnSignalLeftIntensity", 0);
    LIGHTS_OFF.put("turnSignalRightIntensity", 0);
    LIGHTS_OFF.put("turnSignalSide", 0);
  }
  private boolean lightsEnabled = true;
  private boolean skipStartupLights;
  private long independentTakeoffAt;
  private final Runnable startupFrame = this::advanceStartup;
  private final ScreenPoint[] anchorHistory = new ScreenPoint[ANCHOR_HISTORY_SIZE];
  private final long[] anchorTimes = new long[ANCHOR_HISTORY_SIZE];
  private int nextAnchor;
  private long displayIntervalNanos = 16_666_667L;
  private long lastMapFrameTime;
  private long mapFrameIntervalNanos;
  private long cameraSettledTime;
  private boolean cameraMoving;
  private final ViewTreeObserver.OnPreDrawListener beforeDraw = this::beforeDraw;
  private SurfaceTextureListener mapListener;
  private SurfaceTextureListener previousMapListener;
  private NavigationMarkerModel.VisualState visual;
  private NavigationMarkerModel.VisualState frameVisual;
  private float brakeFrom;
  private long brakeStarted;
  private float reachFrom;
  private long reachStarted;
  private Point point;
  private float heading;
  private NavigationMarkerRenderer renderer;
  private NavigationMarkerRenderer.Frame lastSubmitted;
  private boolean projected, paused;
  private ScreenPoint displayAnchor;
  private boolean positionDirty;
  private boolean disposed;
  private Runnable landingDone;

  NavigationMarkerOverlay(Context context, MapView mapView) throws IOException {
    super(context);
    window = mapView.getMapWindow();
    View mapContent = mapView.getChildAt(0);
    mapTexture = mapContent instanceof TextureView ? (TextureView) mapContent : null;
    model = NavigationMarkerModel.load(context);
    visual = new NavigationMarkerModel.VisualState(model, null, Collections.emptyMap());
    frameVisual = visual;
    startup = new NavigationMarkerStartup(model.startupTiming);
    density = getResources().getDisplayMetrics().density;
    cropSize = Math.round(CROP_DP * density);
    setOpaque(false);
    setImportantForAccessibility(IMPORTANT_FOR_ACCESSIBILITY_NO);
    setSurfaceTextureListener(this);
  }

  @Override
  public boolean dispatchTouchEvent(MotionEvent event) {
    return false;
  }

  @Override
  protected void onAttachedToWindow() {
    super.onAttachedToWindow();
    Display display = getDisplay();
    if (display != null && display.getRefreshRate() > 0) {
      displayIntervalNanos = Math.round(1_000_000_000.0 / display.getRefreshRate());
    }
    getViewTreeObserver().addOnPreDrawListener(beforeDraw);
    long now = System.nanoTime();
    if ((!skipStartupLights && startup.running()) || flight.running(now, takeoffElapsed(now)) ||
        navigationRoll.running(now)) {
      postOnAnimation(startupFrame);
    }
    if (mapTexture != null) {
      SurfaceTextureListener previous = mapTexture.getSurfaceTextureListener();
      if (previous != null) {
        previousMapListener = previous;
        mapListener = new SurfaceTextureListener() {
          @Override
          public void onSurfaceTextureAvailable(SurfaceTexture texture, int width, int height) {
            previous.onSurfaceTextureAvailable(texture, width, height);
          }

          @Override
          public void onSurfaceTextureSizeChanged(SurfaceTexture texture, int width, int height) {
            previous.onSurfaceTextureSizeChanged(texture, width, height);
          }

          @Override
          public boolean onSurfaceTextureDestroyed(SurfaceTexture texture) {
            return previous.onSurfaceTextureDestroyed(texture);
          }

          @Override
          public void onSurfaceTextureUpdated(SurfaceTexture texture) {
            previous.onSurfaceTextureUpdated(texture);
            onMapFrame(texture.getTimestamp());
          }
        };
        mapTexture.setSurfaceTextureListener(mapListener);
      }
    }
  }

  @Override
  protected void onDetachedFromWindow() {
    removeCallbacks(startupFrame);
    getViewTreeObserver().removeOnPreDrawListener(beforeDraw);
    if (mapListener != null && mapTexture.getSurfaceTextureListener() == mapListener) {
      mapTexture.setSurfaceTextureListener(previousMapListener);
    }
    mapListener = null;
    previousMapListener = null;
    Arrays.fill(anchorTimes, 0);
    lastMapFrameTime = 0;
    mapFrameIntervalNanos = 0;
    super.onDetachedFromWindow();
  }

  void setPosition(Point point, float heading) {
    if (flight.landing()) finishLanding();
    if (point == null && this.point != null) {
      startup.cancel();
      removeCallbacks(startupFrame);
      lastSubmitted = null;
    } else if (point != null && this.point == null) {
      skipStartupLights = !lightsEnabled;
      independentTakeoffAt = 0;
      startup.begin();
      updateStartupVisual(System.nanoTime());
    }
    this.point = point;
    this.heading = heading;
    refresh();
  }

  void endNavigation(Runnable completed) {
    long now = System.nanoTime();
    if (point == null || flight.landing()) {
      completed.run();
      return;
    }
    if (!projected || paused || (!skipStartupLights && !startup.complete()) ||
        !flight.land(now, takeoffElapsed(now), lightsEnabled)) {
      finishLanding();
      completed.run();
      return;
    }
    landingDone = completed;
    removeCallbacks(startupFrame);
    advanceStartup();
  }

  private void finishLanding() {
    flight.cancel();
    startup.cancel();
    navigationRoll.reset();
    removeCallbacks(startupFrame);
    point = null;
    lastSubmitted = null;
    refresh();
    Runnable completed = landingDone;
    landingDone = null;
    if (completed != null) completed.run();
  }

  void setVisualState(Map<?, ?> update) {
    long now = System.nanoTime();
    float previousBrake = visual.brake;
    float displayedBrake = brakeAt(now);
    float previousReach = visual.headlightReach;
    float displayedReach = reachAt(now);
    visual = new NavigationMarkerModel.VisualState(model, visual, update);
    boolean brakeChanged = visual.brake != previousBrake;
    boolean reachChanged = visual.headlightReach != previousReach;
    if (brakeChanged) {
      brakeFrom = displayedBrake;
      brakeStarted = now;
    }
    if (reachChanged) {
      reachFrom = displayedReach;
      reachStarted = now;
    }
    if (brakeChanged || reachChanged) {
      if (point != null && !paused && startup.complete()) {
        removeCallbacks(startupFrame);
        postOnAnimation(startupFrame);
      }
    }
    if (point != null && update.get("bodyRoll") instanceof Number &&
        navigationRoll.retarget(visual.roll, now) && !paused && !disposed) {
      removeCallbacks(startupFrame);
      postOnAnimation(startupFrame);
    }
    if (point != null) updateStartupVisual(now);
    if (point != null && !paused && !disposed) {
      updateProjection(window.getMap().getCameraPosition());
    }
  }

  void setLightsEnabled(boolean enabled) {
    if (lightsEnabled == enabled) return;
    lightsEnabled = enabled;
    if (point == null) return;
    final long now = System.nanoTime();
    final double elapsed = takeoffElapsed(now);
    if (!skipStartupLights) {
      independentTakeoffAt = now - (long) (Math.max(0, elapsed) * 1_000_000);
    }
    skipStartupLights = true;
    removeCallbacks(startupFrame);
    advanceStartup();
  }

  void setPaused(boolean paused) {
    this.paused = paused;
    removeCallbacks(startupFrame);
    if (paused && flight.landing()) finishLanding();
    if (!paused && point != null) advanceStartup();
    refresh();
  }

  private double takeoffElapsed(long now) {
    if (!skipStartupLights) return startup.takeoffElapsed(now);
    return independentTakeoffAt == 0 ? -1 : (now - independentTakeoffAt) / 1_000_000.0;
  }

  private void updateStartupVisual(long now) {
    final double elapsed = takeoffElapsed(now);
    final float brake = lightsEnabled ? brakeAt(now) : 0;
    final float reach = lightsEnabled ? reachAt(now) : 1;
    if (!flight.landing() && elapsed >= NavigationMarkerFlight.TAKEOFF_MS &&
        lightsEnabled && brake == visual.brake && reach == visual.headlightReach) {
      frameVisual = visual;
      return;
    }
    Map<String, Number> lights = new HashMap<>();
    lights.put("headlightReach", reach);
    lights.put("brakeIntensity", !flight.landing() && startup.complete() ? brake : 0);
    final float height = flight.heightFraction(now, elapsed);
    lights.put("hoverHeight", visual.hover * height);
    lights.put("bodyScale", visual.bodyScale * (.98f + .02f * height));
    lights.put("groundLightScale", visual.groundLightScale * (.93f + .07f * height));
    lights.put("shadowRadius", visual.radius * (.76f + .24f * height));
    lights.put("shadowSoftness", visual.softness * (.52f + .48f * height));
    lights.put("shadowOpacity", Math.min(1, visual.shadowOpacity * (1.33f - .33f * height)));
    if (!lightsEnabled) {
      lights.putAll(LIGHTS_OFF);
    } else if (flight.landing()) {
      lights.put("frontLightIntensity", flight.frontEnabled(now) ? visual.front : 0);
      lights.put("internalLightIntensity", flight.frontEnabled(now) ? visual.internal : 0);
      final float rear = flight.rearFactor(now);
      lights.put("rearLightLeftIntensity", visual.rearLeft * rear);
      lights.put("rearLightRightIntensity", visual.rearRight * rear);
      lights.put("turnSignalLeftIntensity", 0);
      lights.put("turnSignalRightIntensity", 0);
      lights.put("turnSignalSide", 0);
    } else if (!skipStartupLights && !startup.complete()) {
      lights.put("frontLightIntensity", 0);
      lights.put("internalLightIntensity", 0);
      lights.put("rearLightLeftIntensity", startup.rear);
      lights.put("rearLightRightIntensity", startup.rear);
      lights.put("turnSignalLeftIntensity", startup.amber);
      lights.put("turnSignalRightIntensity", startup.amber);
      lights.put("turnSignalSide", 0);
    }
    frameVisual = new NavigationMarkerModel.VisualState(model, visual, lights);
  }

  private void advanceStartup() {
    if (paused || disposed || point == null) return;
    final long now = System.nanoTime();
    if (flight.finished(now)) {
      finishLanding();
      return;
    }
    boolean lightsChanged = (!skipStartupLights && startup.advance(now)) ||
        skipStartupLights || flight.landing() || (startup.complete() && frameVisual != visual);
    if (lightsChanged) {
      updateStartupVisual(now);
    }
    if (renderer != null && lastSubmitted != null &&
        (lightsChanged || lastSubmitted.bodyRoll != navigationRoll.angle(now))) {
      submit(lastSubmitted.matrix);
    }
    if ((!skipStartupLights && startup.running()) || flight.running(now, takeoffElapsed(now)) ||
        (lightsEnabled && (skipStartupLights || startup.complete()) &&
            (brakeChanging(now) || reachChanging(now))) || navigationRoll.running(now)) {
      postOnAnimation(startupFrame);
    }
  }

  private boolean brakeChanging(long now) {
    return brakeStarted != 0 && now - brakeStarted < BRAKE_TRANSITION_NANOS;
  }

  private float brakeAt(long now) {
    if (!brakeChanging(now)) return visual.brake;
    float progress = (float) (now - brakeStarted) / BRAKE_TRANSITION_NANOS;
    return brakeFrom + (visual.brake - brakeFrom) * progress;
  }

  private boolean reachChanging(long now) {
    return reachStarted != 0 && now - reachStarted < REACH_TRANSITION_NANOS;
  }

  private float reachAt(long now) {
    if (!reachChanging(now)) return visual.headlightReach;
    float progress = (float) (now - reachStarted) / REACH_TRANSITION_NANOS;
    return reachFrom + (visual.headlightReach - reachFrom) * progress;
  }

  void refresh() {
    if (point == null || paused || disposed) {
      Arrays.fill(anchorTimes, 0);
      cameraMoving = false;
      cameraSettledTime = 0;
      hideMarker();
      return;
    }
    schedulePosition();
    updateProjection(window.getMap().getCameraPosition());
  }

  void onCameraPositionChanged(CameraPosition camera, boolean finished) {
    if (point == null || paused || disposed) return;
    cameraMoving = !finished;
    if (finished) cameraSettledTime = System.nanoTime();
    updateProjection(camera);
  }

  private void updateProjection(CameraPosition camera) {
    if (point == null || paused || disposed) return;
    if (mapListener == null || !projected) schedulePosition();
    ScreenPoint anchor = visibleAnchor();
    long time = System.nanoTime();
    anchorHistory[nextAnchor] = anchor;
    anchorTimes[nextAnchor] = time;
    nextAnchor = (nextAnchor + 1) % ANCHOR_HISTORY_SIZE;
    if (renderer == null || anchor == null) return;
    float[] matrix = NavigationMarkerProjection.matrix(
        window, camera, point, anchor, density, model.length(camera.getZoom()), cropSize);
    if (matrix == null) return;

    if (lastSubmitted != null && lastSubmitted.heading == heading &&
        lastSubmitted.visual == frameVisual && projectionUnchanged(matrix)) return;
    submit(matrix);
  }

  private void submit(float[] matrix) {
    lastSubmitted = new NavigationMarkerRenderer.Frame(
        matrix, heading, frameVisual, startup.generation(), navigationRoll.angle(System.nanoTime()));
    renderer.submit(lastSubmitted);
  }

  private boolean projectionUnchanged(float[] matrix) {
    float[] previous = lastSubmitted.matrix;
    if (!cameraMoving) return Arrays.equals(previous, matrix);
    // Panning can move the anchor hundreds of pixels without appreciably changing
    // the local shape. Reserve GPU work for changes beyond subpixel coverage.
    float tolerance = 1f / cropSize;
    for (int i = 0; i < matrix.length; i++) {
      if (Math.abs(matrix[i] - previous[i]) > tolerance) return false;
    }
    return true;
  }

  private ScreenPoint visibleAnchor() {
    ScreenPoint anchor = window.worldToScreen(point);
    if (anchor == null) return null;
    float half = cropSize / 2f;
    if (anchor.getX() < -half || anchor.getX() > window.width() + half ||
        anchor.getY() < -half || anchor.getY() > window.height() + half) {
      return null;
    }
    return anchor;
  }

  private void schedulePosition() {
    positionDirty = true;
    invalidate();
  }

  private void onMapFrame(long frameTime) {
    if (frameTime > lastMapFrameTime) {
      long interval = frameTime - lastMapFrameTime;
      if (interval <= MAX_FRAME_AGE_NANOS) {
        mapFrameIntervalNanos = (Math.max(displayIntervalNanos, mapFrameIntervalNanos) + interval) / 2;
      } else {
        mapFrameIntervalNanos = 0;
      }
      lastMapFrameTime = frameTime;
    }
    positionForDisplay(frameTime);
  }

  private boolean beforeDraw() {
    if (positionDirty) {
      SurfaceTexture texture = mapTexture == null ? null : mapTexture.getSurfaceTexture();
      positionForDisplay(texture == null || !cameraMoving ? 0 : texture.getTimestamp());
    }
    return true;
  }

  private void positionForDisplay(long frameTime) {
    positionDirty = false;
    if (point == null || paused || disposed) return;
    ScreenPoint anchor = anchorForFrame(frameTime);
    if (anchor == null) {
      hideMarker();
      return;
    }
    projected = true;
    displayAnchor = anchor;
    float half = cropSize / 2f;
    setTranslationX(anchor.getX() - half);
    setTranslationY(anchor.getY() - half);
    showPresentedMarker(getSurfaceTexture());
  }

  private void showPresentedMarker(SurfaceTexture texture) {
    if (!projected || paused || disposed || texture == null || renderer == null) return;
    long session = startup.generation();
    long timestamp = texture.getTimestamp();
    if (!renderer.hasPresented(session, timestamp)) {
      // A fresh surface is already transparent. Keep it drawable so Android
      // can latch its first buffer while the map itself is stationary.
      setAlpha(timestamp == 0 ? 1f : 1f / 255);
      positionDirty = true;
      postInvalidateOnAnimation();
      return;
    }
    setAlpha(1);
    if (startup.waitingForVisibility() && isShown() && getWindowVisibility() == VISIBLE &&
        bodyIntersectsMap()) {
      final long now = System.nanoTime();
      if (skipStartupLights && independentTakeoffAt == 0) {
        independentTakeoffAt = now;
        removeCallbacks(startupFrame);
        postOnAnimation(startupFrame);
      } else if (!skipStartupLights && startup.firstVisibleFrame(session, now)) {
        removeCallbacks(startupFrame);
        postOnAnimation(startupFrame);
      }
    }
  }

  private boolean bodyIntersectsMap() {
    if (lastSubmitted == null || displayAnchor == null) return false;
    float[] m = lastSubmitted.matrix;
    double heading = Math.toRadians(lastSubmitted.heading);
    double c = Math.cos(heading), s = Math.sin(heading);
    double heightOffset = frameVisual.hover - visual.hover;
    double minX = Double.POSITIVE_INFINITY, minY = Double.POSITIVE_INFINITY;
    double maxX = Double.NEGATIVE_INFINITY, maxY = Double.NEGATIVE_INFINITY;
    for (float[] xBound : model.bodyBounds) {
      for (float[] yBound : model.bodyBounds) {
        for (float[] zBound : model.bodyBounds) {
          double x = c * xBound[0] - s * zBound[2];
          double y = -s * xBound[0] - c * zBound[2];
          double z = yBound[1] + heightOffset;
          double w = m[3] * x + m[7] * y + m[11] * z + 1;
          if (w <= 0) continue;
          double screenX = displayAnchor.getX() + (m[0] * x + m[4] * y + m[8] * z) * cropSize / (2 * w);
          double screenY = displayAnchor.getY() - (m[1] * x + m[5] * y + m[9] * z) * cropSize / (2 * w);
          minX = Math.min(minX, screenX);
          minY = Math.min(minY, screenY);
          maxX = Math.max(maxX, screenX);
          maxY = Math.max(maxY, screenY);
        }
      }
    }
    int width = window.width(), height = window.height();
    if (maxX <= 0 || minX >= width || maxY <= 0 || minY >= height) return false;
    if (minX > 0 && maxX < width && minY > 0 && maxY < height) return true;
    // At the viewport edge, confirm the body's silhouette is actually visible.
    FloatBuffer vertices = model.body.vertices;
    double half = cropSize / 2.0;
    for (int i = 0; i < vertices.capacity(); i += NavigationMarkerModel.Part.STRIDE / Float.BYTES) {
      double lateral = vertices.get(i), rear = vertices.get(i + 2);
      double x = c * lateral - s * rear;
      double y = -s * lateral - c * rear;
      double z = vertices.get(i + 1) + heightOffset;
      double w = m[3] * x + m[7] * y + m[11] * z + 1;
      if (w <= 0) continue;
      double screenX = displayAnchor.getX() + (m[0] * x + m[4] * y + m[8] * z) * half / w;
      double screenY = displayAnchor.getY() - (m[1] * x + m[5] * y + m[9] * z) * half / w;
      if (screenX > 0 && screenX < width && screenY > 0 && screenY < height) return true;
    }
    return false;
  }

  private ScreenPoint anchorForFrame(long frameTime) {
    ScreenPoint latest = visibleAnchor();
    long now = System.nanoTime();
    long age = now - frameTime;
    if (latest == null || frameTime <= 0 || age <= 0 || age > MAX_FRAME_AGE_NANOS) return latest;
    if (!cameraMoving && frameTime >= cameraSettledTime) return latest;

    // TextureView can still report the previously latched map buffer. Sample between
    // that buffer and the live camera using the map's measured frame cadence.
    long frameInterval = Math.max(displayIntervalNanos, mapFrameIntervalNanos);
    long targetTime = now - Math.min(age / 2, frameInterval);
    ScreenPoint newer = latest;
    long newerTime = now;
    for (int i = 1; i <= ANCHOR_HISTORY_SIZE; i++) {
      int index = (nextAnchor + ANCHOR_HISTORY_SIZE - i) % ANCHOR_HISTORY_SIZE;
      long time = anchorTimes[index];
      ScreenPoint anchor = anchorHistory[index];
      if (time == 0 || anchor == null) break;
      if (time == targetTime) return anchor;
      if (time < targetTime) {
        if (newerTime - time > 3 * frameInterval) {
          return targetTime - time < newerTime - targetTime ? anchor : newer;
        }
        float fraction = (float) (targetTime - time) / (newerTime - time);
        return new ScreenPoint(
            anchor.getX() + (newer.getX() - anchor.getX()) * fraction,
            anchor.getY() + (newer.getY() - anchor.getY()) * fraction);
      }
      newer = anchor;
      newerTime = time;
    }
    return latest;
  }

  private void hideMarker() {
    projected = false;
    displayAnchor = null;
    setAlpha(0);
  }

  @Override
  public void onSurfaceTextureAvailable(SurfaceTexture texture, int width, int height) {
    if (disposed) return;
    renderer = new NavigationMarkerRenderer(texture, cropSize, model);
    refresh();
  }

  @Override
  public void onSurfaceTextureSizeChanged(SurfaceTexture texture, int width, int height) {
    refresh();
  }

  @Override
  public void onSurfaceTextureUpdated(SurfaceTexture texture) {
    if (texture == getSurfaceTexture()) showPresentedMarker(texture);
  }

  @Override
  public boolean onSurfaceTextureDestroyed(SurfaceTexture texture) {
    if (renderer == null) return true;
    renderer.close();
    renderer = null;
    lastSubmitted = null;
    // EGL still owns the surface until the render thread has finished.
    return false;
  }

  void dispose() {
    disposed = true;
    finishLanding();
  }
}
