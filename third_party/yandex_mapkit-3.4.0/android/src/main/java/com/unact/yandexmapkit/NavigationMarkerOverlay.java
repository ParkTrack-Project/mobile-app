package com.unact.yandexmapkit;

import android.content.Context;
import android.graphics.SurfaceTexture;
import android.view.MotionEvent;
import android.view.TextureView;

import com.yandex.mapkit.ScreenPoint;
import com.yandex.mapkit.geometry.Point;
import com.yandex.mapkit.map.CameraPosition;
import com.yandex.mapkit.map.MapWindow;

import java.io.IOException;
import java.util.Collections;
import java.util.Map;

/** Touch-through overlay colocated with the MapKit view, in physical screen pixels. */
final class NavigationMarkerOverlay extends TextureView implements TextureView.SurfaceTextureListener {
  private static final int CROP_DP = 256;
  final int cropSize;
  private final float density;
  private final MapWindow window;
  private final NavigationMarkerModel model;
  private NavigationMarkerModel.VisualState visual;
  private Point point;
  private float heading;
  private NavigationMarkerRenderer renderer;
  private boolean rendered, projected, paused;
  private boolean disposed;

  NavigationMarkerOverlay(Context context, MapWindow window) throws IOException {
    super(context);
    this.window = window;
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

  void setPosition(Point point, float heading) {
    this.point = point;
    this.heading = heading;
    refresh();
  }

  void setVisualState(Map<?, ?> update) {
    visual = new NavigationMarkerModel.VisualState(model, visual, update);
    refresh();
  }

  void setPaused(boolean paused) {
    this.paused = paused;
    refresh();
  }

  void refresh() {
    if (point == null || paused || disposed) {
      hideMarker();
      return;
    }
    updateProjection(window.getMap().getCameraPosition());
  }

  void updateProjection(CameraPosition camera) {
    if (point == null || paused || disposed) return;
    ScreenPoint anchor = window.worldToScreen(point);
    float half = cropSize / 2f;
    if (anchor == null || anchor.getX() < -half || anchor.getX() > window.width() + half ||
        anchor.getY() < -half || anchor.getY() > window.height() + half) {
      hideMarker();
      return;
    }
    float[] matrix = NavigationMarkerProjection.matrix(
        window, camera, point, anchor, density, model.length(camera.getZoom()), cropSize);
    if (matrix == null) {
      hideMarker();
      return;
    }
    projected = true;
    setTranslationX(anchor.getX() - half);
    setTranslationY(anchor.getY() - half);
    if (renderer != null) {
      renderer.submit(new NavigationMarkerRenderer.Frame(matrix, heading, visual));
    }
    // The view must be drawable for TextureView to attach its first surface.
    setAlpha(1);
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
    // EGL still owns the surface until the render thread has finished.
    return false;
  }

  void dispose() {
    disposed = true;
    hideMarker();
  }
}
