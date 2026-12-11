package com.unact.yandexmapkit;

import static android.opengl.EGL14.*;
import static android.opengl.GLES20.*;

import android.graphics.SurfaceTexture;
import android.opengl.EGLConfig;
import android.opengl.EGLContext;
import android.opengl.EGLDisplay;
import android.opengl.EGLExt;
import android.opengl.EGLSurface;
import android.os.Handler;
import android.os.HandlerThread;
import android.util.Log;

import java.util.concurrent.atomic.AtomicBoolean;
import java.util.concurrent.atomic.AtomicReference;

/** Renders just the marker-sized transparent surface, with hardware depth and coverage. */
final class NavigationMarkerRenderer {
  static final class Frame {
    final float[] matrix;
    final float heading;
    final NavigationMarkerModel.VisualState visual;
    final long session;
    final float bodyRoll;

    Frame(float[] matrix, float heading, NavigationMarkerModel.VisualState visual, long session, float bodyRoll) {
      this.matrix = matrix;
      this.heading = heading;
      this.visual = visual;
      this.session = session;
      this.bodyRoll = bodyRoll;
    }
  }

  private static final String TAG = "NavigationMarker";
  private static final String LIGHT_TAG = "ParkTrackTurnSignal";
  private int lastSignalSide;
  private boolean lastSignalOn;
  private final SurfaceTexture texture;
  private final NavigationMarkerModel model;
  private static final class Presentation {
    final long session, timestamp;

    Presentation(long session, long timestamp) {
      this.session = session;
      this.timestamp = timestamp;
    }
  }

  private volatile Presentation presentation;
  private final HandlerThread thread = new HandlerThread(TAG);
  private final Handler handler;
  private final AtomicReference<Frame> pending = new AtomicReference<>();
  private final AtomicBoolean queued = new AtomicBoolean();
  private final int[] buffers;
  private final Runnable render = this::renderPending;
  private volatile boolean closed;

  private EGLDisplay display = EGL_NO_DISPLAY;
  private EGLContext context = EGL_NO_CONTEXT;
  private EGLSurface surface = EGL_NO_SURFACE;
  private int program;
  private int position, normal, uv;
  private int projection, heading, viewDirection, pitch, roll, hover, kind, radius, strength,
      softness, internalIntensity, rearIntensity, turnIntensity, brakeIntensity, headlightReach, attached, bodyScale, groundLightScale;

  NavigationMarkerRenderer(SurfaceTexture texture, int size, NavigationMarkerModel model) {
    this.texture = texture;
    this.model = model;
    buffers = new int[model.parts.length * 2];
    thread.start();
    handler = new Handler(thread.getLooper());
    handler.post(() -> {
      try {
        initialize(size);
      } catch (RuntimeException error) {
        Log.e(TAG, "Unable to initialize the marker surface", error);
        releaseGl();
      }
    });
  }

  void submit(Frame frame) {
    if (closed) return;
    pending.set(frame);
    enqueue();
  }

  boolean hasPresented(long session, long textureTimestamp) {
    Presentation first = presentation;
    return first != null && first.session == session && textureTimestamp >= first.timestamp;
  }

  private void enqueue() {
    // At most one future draw. Coalesce location and camera updates while the GPU is busy.
    if (queued.compareAndSet(false, true)) handler.post(render);
  }

  private void renderPending() {
    Frame frame = pending.getAndSet(null);
    if (!closed && program != 0 && frame != null) {
      draw(frame);
      long timestamp = System.nanoTime();
      EGLExt.eglPresentationTimeANDROID(display, surface, timestamp);
      if (presentation == null || presentation.session != frame.session) {
        presentation = new Presentation(frame.session, timestamp);
      }
      eglSwapBuffers(display, surface);
    }
    queued.set(false);
    if (!closed && pending.get() != null) enqueue();
  }

  private void initialize(int size) {
    display = eglGetDisplay(EGL_DEFAULT_DISPLAY);
    require(display != EGL_NO_DISPLAY && eglInitialize(display, null, 0, null, 0), "EGL display");
    EGLConfig config = chooseConfig(4, 24);
    int scale = 1;
    if (config == null) config = chooseConfig(2, 24);
    if (config == null) {
      config = chooseConfig(0, 24);
      if (config == null) config = chooseConfig(0, 16);
      scale = 2;
    }
    require(config != null, "RGBA depth configuration");
    texture.setDefaultBufferSize(size * scale, size * scale);
    int[] end = {EGL_NONE};
    context = eglCreateContext(display, config, EGL_NO_CONTEXT,
        new int[] {EGL_CONTEXT_CLIENT_VERSION, 2, EGL_NONE}, 0);
    surface = eglCreateWindowSurface(display, config, texture, end, 0);
    require(context != EGL_NO_CONTEXT && surface != EGL_NO_SURFACE &&
        eglMakeCurrent(display, surface, surface, context), "marker context");
    eglSwapInterval(display, 0);
    int[] viewport = new int[2];
    eglQuerySurface(display, surface, EGL_WIDTH, viewport, 0);
    eglQuerySurface(display, surface, EGL_HEIGHT, viewport, 1);
    glViewport(0, 0, viewport[0], viewport[1]);

    int vertex = compile(GL_VERTEX_SHADER, model.vertexSource);
    int fragment = compile(GL_FRAGMENT_SHADER, model.fragmentSource);
    program = glCreateProgram();
    glAttachShader(program, vertex);
    glAttachShader(program, fragment);
    glLinkProgram(program);
    glDeleteShader(vertex);
    glDeleteShader(fragment);
    int[] status = new int[1];
    glGetProgramiv(program, GL_LINK_STATUS, status, 0);
    if (status[0] == 0) throw new IllegalStateException(glGetProgramInfoLog(program));

    glUseProgram(program);
    position = glGetAttribLocation(program, "aPosition");
    normal = glGetAttribLocation(program, "aNormal");
    uv = glGetAttribLocation(program, "aUv");
    glEnableVertexAttribArray(position);
    glEnableVertexAttribArray(normal);
    glEnableVertexAttribArray(uv);
    glUniform2f(uniform("uAnchor"), 0, 0);
    glUniform4f(uniform("uCrop"), 1, 1, 0, 0);
    glUniform1f(uniform("uScale"), 1);
    glUniform1f(uniform("uNorthSign"), 1);
    projection = uniform("uViewProjection");
    heading = uniform("uHeading");
    viewDirection = uniform("uViewDirection");
    pitch = uniform("uPitch");
    roll = uniform("uRoll");
    hover = uniform("uHover");
    bodyScale = uniform("uBodyScale");
    groundLightScale = uniform("uGroundLightScale");
    kind = uniform("uKind");
    radius = uniform("uRadius");
    strength = uniform("uStrength");
    softness = uniform("uSoftness");
    internalIntensity = uniform("uInternalIntensity");
    rearIntensity = uniform("uRearIntensity");
    turnIntensity = uniform("uTurnSignalIntensity");
    brakeIntensity = uniform("uBrakeIntensity");
    headlightReach = uniform("uHeadlightReach");
    attached = uniform("uAttached");

    glGenBuffers(buffers.length, buffers, 0);
    for (int i = 0; i < model.parts.length; i++) {
      NavigationMarkerModel.Part part = model.parts[i];
      glBindBuffer(GL_ARRAY_BUFFER, buffers[i * 2]);
      glBufferData(GL_ARRAY_BUFFER, part.vertices.capacity() * Float.BYTES, part.vertices, GL_STATIC_DRAW);
      glBindBuffer(GL_ELEMENT_ARRAY_BUFFER, buffers[i * 2 + 1]);
      glBufferData(GL_ELEMENT_ARRAY_BUFFER, part.indices.capacity() * Short.BYTES, part.indices, GL_STATIC_DRAW);
    }
    glBlendFunc(GL_ONE, GL_ONE_MINUS_SRC_ALPHA);
    glDepthFunc(GL_LEQUAL);
    glCullFace(GL_BACK);
    glFrontFace(GL_CCW);
    glClearColor(0, 0, 0, 0);
  }

  private EGLConfig chooseConfig(int samples, int depth) {
    int[] attributes = {
      EGL_RENDERABLE_TYPE, EGL_OPENGL_ES2_BIT, EGL_SURFACE_TYPE, EGL_WINDOW_BIT,
      EGL_RED_SIZE, 8, EGL_GREEN_SIZE, 8, EGL_BLUE_SIZE, 8, EGL_ALPHA_SIZE, 8,
      EGL_DEPTH_SIZE, depth, EGL_SAMPLE_BUFFERS, samples == 0 ? 0 : 1, EGL_SAMPLES, samples, EGL_NONE
    };
    EGLConfig[] configurations = new EGLConfig[1];
    int[] count = new int[1];
    if (eglChooseConfig(display, attributes, 0, configurations, 0, 1, count, 0) && count[0] > 0) {
      return configurations[0];
    }
    return null;
  }

  private static void require(boolean valid, String step) {
    if (!valid) throw new IllegalStateException(step + " (EGL " + Integer.toHexString(eglGetError()) + ")");
  }

  private static int compile(int type, String source) {
    int shader = glCreateShader(type);
    glShaderSource(shader, source);
    glCompileShader(shader);
    int[] status = new int[1];
    glGetShaderiv(shader, GL_COMPILE_STATUS, status, 0);
    if (status[0] == 0) throw new IllegalStateException(glGetShaderInfoLog(shader));
    return shader;
  }

  private int uniform(String name) {
    return glGetUniformLocation(program, name);
  }

  private static void rotation(int location, double angle) {
    glUniform2f(location, (float) Math.cos(angle), (float) Math.sin(angle));
  }

  private void draw(Frame frame) {
    float[] m = frame.matrix;
    NavigationMarkerModel.VisualState state = frame.visual;
    glDepthMask(true);
    glClear(GL_COLOR_BUFFER_BIT | GL_DEPTH_BUFFER_BIT);
    glUniformMatrix4fv(projection, 1, false, m, 0);
    double angle = Math.toRadians(frame.heading);
    float c = (float) Math.cos(angle), s = (float) Math.sin(angle);
    glUniform2f(heading, c, s);
    float east = -m[3], north = -m[7], up = -m[11];
    float length = (float) Math.sqrt(east * east + north * north + up * up);
    if (length > 0) {
      glUniform3f(viewDirection, (c * east - s * north) / length, up / length,
          (-s * east - c * north) / length);
    } else {
      glUniform3f(viewDirection, 0, 1, 0);
    }
    rotation(pitch, state.pitch);
    rotation(roll, frame.bodyRoll);
    glUniform1f(hover, state.hover);
    glUniform1f(bodyScale, state.bodyScale);
    glUniform1f(groundLightScale, state.groundLightScale);
    glUniform1f(radius, state.radius);
    glUniform1f(softness, state.softness);
    glUniform1f(internalIntensity, state.internal);
    glUniform2f(rearIntensity, state.rearLeft, state.rearRight);
    glUniform2f(turnIntensity, state.turnLeft, state.turnRight);
    glUniform1f(brakeIntensity, state.brake);
    glUniform1f(headlightReach, state.headlightReach);
    boolean rearLighting = state.rearLeft > 0 || state.rearRight > 0 ||
        state.turnLeft > 0 || state.turnRight > 0;

    glDisable(GL_DEPTH_TEST);
    glDisable(GL_CULL_FACE);
    glEnable(GL_BLEND);
    glDepthMask(false);
    for (int i = 0; i < model.parts.length; i++) {
      NavigationMarkerModel.Part part = model.parts[i];
      if (part.kind >= 3 && !rearLighting) continue;
      float intensity = part.kind >= 3 || part.control < 0 ? 1 : state.values[part.control];
      if (intensity == 0) continue;
      if (part.kind == 0) {
        glEnable(GL_DEPTH_TEST);
        glEnable(GL_CULL_FACE);
        glDisable(GL_BLEND);
        glDepthMask(true);
      } else if (part.attached) {
        glDisable(GL_CULL_FACE);
        glEnable(GL_BLEND);
        glDepthMask(false);
      }
      glUniform1f(kind, part.kind);
      glUniform1f(strength, intensity);
      glUniform1f(attached, part.attached ? 1 : 0);
      glBindBuffer(GL_ARRAY_BUFFER, buffers[i * 2]);
      glVertexAttribPointer(position, 3, GL_FLOAT, false, NavigationMarkerModel.Part.STRIDE, 0);
      glVertexAttribPointer(normal, 3, GL_FLOAT, false, NavigationMarkerModel.Part.STRIDE, 12);
      glVertexAttribPointer(uv, 2, GL_FLOAT, false, NavigationMarkerModel.Part.STRIDE, 24);
      glBindBuffer(GL_ELEMENT_ARRAY_BUFFER, buffers[i * 2 + 1]);
      glDrawElements(GL_TRIANGLES, part.indices.capacity(), GL_UNSIGNED_SHORT, 0);
    }
    final boolean on = state.turnSide != 0 && (state.turnLeft > 0 || state.turnRight > 0);
    if (state.turnSide != lastSignalSide || on != lastSignalOn) {
      lastSignalSide = state.turnSide;
      lastSignalOn = on;
      final float brakeGain = 1 + .62f * state.brake;
      Log.d(LIGHT_TAG, "phase=" + (state.turnSide == 0 ? "inactive" : on ? "on" : "off")
          + " side=" + (state.turnSide < 0 ? "left" : state.turnSide > 0 ? "right" : "none")
          + " redLeft=" + state.rearLeft * brakeGain + " redRight=" + state.rearRight * brakeGain
          + " amberLeft=" + state.turnLeft + " amberRight=" + state.turnRight);
    }
  }

  void close() {
    closed = true;
    pending.set(null);
    handler.post(() -> {
      releaseGl();
      texture.release();
      thread.quitSafely();
    });
  }

  private void releaseGl() {
    if (display == EGL_NO_DISPLAY) return;
    // The EGL context owns the program and buffers.
    program = 0;
    eglMakeCurrent(display, EGL_NO_SURFACE, EGL_NO_SURFACE, EGL_NO_CONTEXT);
    if (surface != EGL_NO_SURFACE) eglDestroySurface(display, surface);
    if (context != EGL_NO_CONTEXT) eglDestroyContext(display, context);
    eglTerminate(display);
    eglReleaseThread();
    display = EGL_NO_DISPLAY;
  }
}
