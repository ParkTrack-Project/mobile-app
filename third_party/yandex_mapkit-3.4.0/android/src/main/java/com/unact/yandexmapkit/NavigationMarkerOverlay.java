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
import java.util.Arrays;
import java.util.Collections;
import java.util.Map;

/** Touch-through overlay colocated with the MapKit view, in physical screen pixels. */
final class NavigationMarkerOverlay extends TextureView implements TextureView.SurfaceTextureListener {
  private static final int CROP_DP = 256;
  private static final int ANCHOR_HISTORY_SIZE = 32;
  private static final long MAX_FRAME_AGE_NANOS = 500_000_000L;
  final int cropSize;
  private final float density;
  private final MapWindow window;
  private final TextureView mapTexture;
  private final NavigationMarkerModel model;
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
  private Point point;
  private float heading;
  private NavigationMarkerRenderer renderer;
  private NavigationMarkerRenderer.Frame lastSubmitted;
  private boolean rendered, projected, paused;
  private boolean positionDirty;
  private boolean disposed;

  NavigationMarkerOverlay(Context context, MapView mapView) throws IOException {
    super(context);
    window = mapView.getMapWindow();
    View mapContent = mapView.getChildAt(0);
    mapTexture = mapContent instanceof TextureView ? (TextureView) mapContent : null;
    model = NavigationMarkerModel.load(context);
    visual = new NavigationMarkerModel.VisualState(model, null, Collections.emptyMap());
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
    this.point = point;
    this.heading = heading;
    refresh();
  }

  void setVisualState(Map<?, ?> update) {
    visual = new NavigationMarkerModel.VisualState(model, visual, update);
    if (point != null && !paused && !disposed) {
      updateProjection(window.getMap().getCameraPosition());
    }
  }

  void setPaused(boolean paused) {
    this.paused = paused;
    refresh();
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
        lastSubmitted.visual == visual && projectionUnchanged(matrix)) return;
    lastSubmitted = new NavigationMarkerRenderer.Frame(matrix, heading, visual);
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
    float half = cropSize / 2f;
    setTranslationX(anchor.getX() - half);
    setTranslationY(anchor.getY() - half);
    setAlpha(1);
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
    if (rendered) setAlpha(0);
  }

  @Override
  public void onSurfaceTextureAvailable(SurfaceTexture texture, int width, int height) {
    if (disposed) return;
    rendered = false;
    renderer = new NavigationMarkerRenderer(texture, cropSize, model, () -> post(() -> {
      if (getSurfaceTexture() != texture || disposed) return;
      rendered = true;
      if (!projected) hideMarker();
    }));
    refresh();
  }

  @Override
  public void onSurfaceTextureSizeChanged(SurfaceTexture texture, int width, int height) {
    refresh();
  }

  @Override
  public void onSurfaceTextureUpdated(SurfaceTexture texture) {}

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
    hideMarker();
  }
}
