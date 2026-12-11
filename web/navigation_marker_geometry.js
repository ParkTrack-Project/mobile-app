/* Procedural geometry and visual controls in units of one marker body length. */
(() => {
  'use strict';

  const config = Object.freeze({
    width: .885,
    pivot: .57,
    clearance: .055,
    // At navigation zooms 17–18 the source is 9–10 logical px behind the nose.
    frontLightOrigin: .192,
    frontLightReach: .322,
    frontLightHalfWidth: .611,
  });
  const zoomScale = [[10, 22.4], [12, 26.6], [13, 30.8], [14, 35],
    [15, 39.2], [16, 43.4], [17, 47.6], [18, 51.8]];
  const defaultVisualState = Object.freeze({
    brakeIntensity: 0,
    headlightReach: 1,
    frontLightIntensity: 1,
    internalLightIntensity: 1,
    rearLightLeftIntensity: 1,
    rearLightRightIntensity: 1,
    turnSignalLeftIntensity: 0,
    turnSignalRightIntensity: 0,
    hoverHeight: config.clearance,
    bodyScale: 1,
    groundLightScale: 1,
    shadowOpacity: .34,
    shadowRadius: .48,
    shadowSoftness: .36,
    bodyPitch: 0,
    bodyRoll: 0,
  });

  // Milliseconds after the first visible frame. The native exporter writes
  // these same phase boundaries into the Android marker resource.
  const startupTiming = Object.freeze({
    firstFlash: 1500,
    firstOff: 1833,
    secondFlash: 2166,
    secondOff: 2499,
    rearStart: 2832,
    rearFull: 3032,
    end: 3532,
  });
  const startupBoundaries = Object.values(startupTiming);

  class NavigationMarkerStartup {
    #startedAt = null;
    #pausedAt = null;
    #complete = false;
    #cancelled = false;

    get running() {
      return this.#startedAt !== null && !this.#complete && !this.#cancelled;
    }

    get waitingForVisibility() {
      return this.#startedAt === null && !this.#cancelled;
    }

    firstVisibleFrame(now) {
      if (this.waitingForVisibility) this.#startedAt = now;
    }

    takeoffElapsed(now) {
      return this.#startedAt === null || this.#cancelled ? -1 : (this.#pausedAt ?? now) - this.#startedAt - startupTiming.end;
    }

    pause(now) {
      if (this.running && this.#pausedAt === null) this.#pausedAt = now;
    }

    resume(now) {
      if (this.#pausedAt === null) return;
      this.#startedAt += Math.max(0, now - this.#pausedAt);
      this.#pausedAt = null;
    }

    nextVisualChange(now) {
      if (!this.running || this.#pausedAt !== null) return Infinity;
      const elapsed = now - this.#startedAt;
      if (elapsed >= startupTiming.rearStart && elapsed < startupTiming.rearFull) return now;
      const boundary = startupBoundaries.find((ms) => ms > elapsed);
      return boundary === undefined ? Infinity : this.#startedAt + boundary;
    }

    apply(now, visual) {
      const { firstFlash, firstOff, secondFlash, secondOff, rearStart, rearFull, end } =
        startupTiming;
      const elapsed = this.#startedAt === null || this.#cancelled
        ? 0 : (this.#pausedAt ?? now) - this.#startedAt;
      if (elapsed >= end) {
        this.#complete = true;
        return visual;
      }
      const amber = Number((elapsed >= firstFlash && elapsed < firstOff) ||
        (elapsed >= secondFlash && elapsed < secondOff));
      const rear = clamp((elapsed - rearStart) / (rearFull - rearStart), 0, 1);
      return {
        ...visual,
        frontLightIntensity: 0,
        internalLightIntensity: 0,
        brakeIntensity: 0,
        rearLightLeftIntensity: rear,
        rearLightRightIntensity: rear,
        turnSignalLeftIntensity: amber,
        turnSignalRightIntensity: amber,
      };
    }

    cancel() {
      this.#cancelled = true;
    }
  }

  const mix = (a, b, t) => a + (b - a) * t;
  const lerp = (a, b, t) => a.map((v, i) => mix(v, b[i], t));
  const clamp = (v, min, max) => Math.min(max, Math.max(min, v));
  const flightTiming = Object.freeze({ takeoff: 650, landing: 600, rearFade: 200 });
  function flightEase(input) {
    const progress = clamp(input, 0, 1);
    return progress * progress * (3 - 2 * progress);
  }

  class NavigationMarkerFlight {
    #landingAt = null;
    #landingHeight = 0;
    #fadeDuration = flightTiming.rearFade;

    get landing() {
      return this.#landingAt !== null;
    }

    land(now, takeoffElapsed, lightsEnabled = true) {
      if (this.landing || takeoffElapsed < 0) return false;
      this.#landingHeight = flightEase(takeoffElapsed / flightTiming.takeoff);
      this.#landingAt = now;
      this.#fadeDuration = lightsEnabled ? flightTiming.rearFade : 0;
      return true;
    }

    cancel() {
      this.#landingAt = null;
    }

    finished(now) {
      return this.landing && now - this.#landingAt >= flightTiming.landing + this.#fadeDuration;
    }

    running(now, takeoffElapsed) {
      return this.landing
        ? !this.finished(now)
        : takeoffElapsed >= 0 && takeoffElapsed < flightTiming.takeoff;
    }

    apply(now, takeoffElapsed, visual) {
      if (!this.landing && takeoffElapsed >= flightTiming.takeoff) return visual;
      const elapsed = this.landing ? now - this.#landingAt : 0;
      const height = this.landing
        ? this.#landingHeight * (1 - flightEase(elapsed / flightTiming.landing))
        : flightEase(takeoffElapsed / flightTiming.takeoff);
      const state = {
        ...visual,
        hoverHeight: visual.hoverHeight * height,
        bodyScale: visual.bodyScale * mix(.98, 1, height),
        groundLightScale: visual.groundLightScale * mix(.93, 1, height),
        shadowRadius: visual.shadowRadius * mix(.76, 1, height),
        shadowSoftness: visual.shadowSoftness * mix(.52, 1, height),
        shadowOpacity: Math.min(1, visual.shadowOpacity * mix(1.33, 1, height)),
      };
      if (this.landing) {
        const rear = 1 - flightEase((elapsed - flightTiming.landing) / flightTiming.rearFade);
        state.rearLightLeftIntensity *= rear;
        state.rearLightRightIntensity *= rear;
        state.turnSignalLeftIntensity = 0;
        state.turnSignalRightIntensity = 0;
        if (elapsed >= flightTiming.landing) {
          state.frontLightIntensity = 0;
          state.internalLightIntensity = 0;
        }
      }
      return state;
    }
  }

  function visualState(previous, update) {
    const state = { ...previous };
    for (const key of Object.keys(defaultVisualState)) {
      if (!Number.isFinite(update[key])) continue;
      if (key === 'bodyPitch' || key === 'bodyRoll') state[key] = clamp(update[key], -Math.PI/2, Math.PI/2);
      else if (key === 'shadowRadius') state[key] = clamp(update[key], .01, 2);
      else if (key === 'headlightReach') state[key] = clamp(update[key], .85, 1.25);
      else state[key] = clamp(update[key], 0, 1);
    }
    return Object.freeze(state);
  }

  function markerLength(zoom) {
    for (let i = 1; i < zoomScale.length; i++) {
      const [end, next] = zoomScale[i];
      if (zoom <= end) {
        const [start, length] = zoomScale[i - 1];
        return mix(length, next, Math.max(0, (zoom - start) / (end - start)));
      }
    }
    return zoomScale.at(-1)[1];
  }

  const tip = [0, 0, .078];
  const ridge = [0, .642, .332];
  const corner = 40;
  const silhouette = [
    [16, tip, [.062, 0, .078], [.134, .133, .109], [.204, .289, .122]],
    [20, [.204, .289, .122], [.305, .502, .137], [.412, .737, .152], [.436, .851, .162]],
    [16, [.436, .851, .162], [.465, .961, .146], [.405, 1.031, .111], [.335, .983, .103]],
    [16, [.335, .983, .103], [.252, .947, .097], [.084, .890, .102], [0, .875, .108]],
  ];

  function outline() {
    const points = [tip];
    for (const [count, a, b, c, d] of silhouette) {
      for (let i = 1; i <= count; i++) {
        const t = i/count;
        const middle = lerp(b, c, t);
        points.push(lerp(lerp(lerp(a, b, t), middle, t),
          lerp(middle, lerp(c, d, t), t), t));
      }
    }
    const length = Math.max(...points.map((p) => p[1]));
    const width = 2 * Math.max(...points.map((p) => p[0]));
    return points.map(([x, y, z]) => [x * config.width/width, y/length, z]);
  }

  class Surface {
    constructor(id, kind, control, attached = false) {
      this.id = id;
      this.kind = kind;
      this.control = control;
      this.attached = attached;
      this.positions = [];
      this.uv = [];
      this.indices = [];
    }

    grid(rows, columns, point, flip = false) {
      const first = this.positions.length/3;
      for (let i = 0; i < rows; i++) {
        for (let j = 0; j < columns; j++) {
          const [x, y, z, u, v] = point(i, j);
          this.positions.push(x, z, y-config.pivot);
          this.uv.push(u, v);
          if (i === 0 || j === 0) continue;
          const d = first + i*columns + j;
          const c = d - 1;
          const b = d - columns;
          const a = b - 1;
          this.indices.push(...(flip ? [a, b, c, b, d, c] : [a, c, b, b, c, d]));
        }
      }
    }

    finalize() {
      const { positions, indices } = this;
      const normals = new Float32Array(positions.length);
      for (let i = 0; i < indices.length; i += 3) {
        const [a, b, c] = indices.slice(i, i + 3).map((value) => value * 3);
        const [x, y, z] = [0, 1, 2].map((axis) => positions[b + axis] - positions[a + axis]);
        const [u, v, w] = [0, 1, 2].map((axis) => positions[c + axis] - positions[a + axis]);
        for (const index of [a, b, c]) {
          normals[index] += y*w-z*v;
          normals[index+1] += z*u-x*w;
          normals[index+2] += x*v-y*u;
        }
      }
      for (let i = 0; i < normals.length; i += 3) {
        const length = Math.hypot(normals[i], normals[i+1], normals[i+2]);
        if (length === 0) normals[i+1] = 1;
        else for (let j = 0; j < 3; j++) normals[i+j] /= length;
      }
      this.positions = new Float32Array(positions);
      this.uv = new Float32Array(this.uv);
      this.indices = new Uint16Array(indices);
      this.normals = normals;
      return this;
    }
  }

  function roofPoint(origin, edge, across, crown) {
    const p = lerp(origin, edge, across);
    p[2] += crown * Math.sin(Math.PI*across) * Math.abs(edge[0])/(config.width/2);
    return p;
  }

  function buildBody(outside) {
    const body = new Surface('body', 0, null, true);
    for (const side of [-1, 1]) {
      for (const rear of [false, true]) {
        const samples = rear ? outside.slice(corner) : outside.slice(0, corner+1);
        body.grid(samples.length, 9, (i, j) => {
          const edge = samples[i];
          const amount = edge[1]/outside[corner][1];
          const origin = rear ? ridge : lerp(tip, ridge, amount);
          const across = j/8;
          const crown = .019 + (rear ? 0 : .018*Math.sin(Math.PI*amount));
          const [x, y, z] = roofPoint(origin, edge, across, crown);
          return [side*x, y, z, across, rear ? 1 : 0];
        }, side < 0);
      }
      body.grid(outside.length, 5, (i, j) => {
        const [x, y, z] = outside[i];
        const inset = [1, .995, .975, .944, 0][j];
        const height = [1, .74, .28, 0, 0][j];
        const along = [1, .994, .979, .958, 0][j];
        return [side*x*inset, mix(config.pivot, y, along),
          mix(config.clearance, z, height), 1, mix(i > corner ? 1 : 0, 2, j/4)];
      }, side < 0);
    }
    return body;
  }

  function lamp(outside, side, id, kind, control, spread, lift) {
    const surface = new Surface(id, kind, control, true);
    surface.grid(33, 7, (i, j) => {
      const t = i/32;
      const u = 2*j/6-1;
      const at = mix(40.6, 57.4, t);
      const index = Math.floor(at);
      const [x0, y0, z0] = lerp(outside[index], outside[index+1], at-index);
      const dx = outside[index+1][0] - outside[index-1][0];
      const dy = outside[index+1][1] - outside[index-1][1];
      const size = Math.hypot(dx, dy);
      const taper = Math.sin(Math.PI*t) ** .58 * mix(1.23, .53, t);
      const offset = u*spread*taper - mix(.023, .039, t);
      const x = x0 + dy/size*offset;
      const y = y0 - dx/size*offset;
      let z = z0;
      for (let k = corner-4; k < outside.length-1; k++) {
        const a = outside[k], b = outside[k+1];
        const sx = b[0]-a[0], sy = b[1]-a[1];
        const forward = y-ridge[1], ay = a[1]-ridge[1];
        const determinant = x*sy-forward*sx;
        if (Math.abs(determinant) < 1e-8) continue;
        const step = (a[0]*forward-ay*x)/determinant;
        if (step < 0 || step > 1) continue;
        const radial = (a[0]*sy-ay*sx)/determinant;
        z = roofPoint(ridge, lerp(a, b, step), 1/radial, .019)[2];
        break;
      }
      return [side*x, y, Math.max(config.clearance, z)+lift, u, t];
    }, side < 0);
    return surface;
  }

  function ground(id, kind, control, x, y, width, length) {
    const surface = new Surface(id, kind, control);
    surface.grid(2, 2, (i, j) => {
      const u = 2*j-1, v = 2*i-1;
      return [x+u*width, y+v*length, 0, u, v];
    });
    return surface;
  }

  let geometry;
  function model() {
    if (geometry) return geometry;
    const outside = outline();
    const { frontLightOrigin, frontLightReach, frontLightHalfWidth } = config;
    const body = buildBody(outside);
    const parts = [
      ground('shadow', 1, 'shadowOpacity', 0, .68, 1, 1),
      ground('frontLight', 2, 'frontLightIntensity', 0, (frontLightOrigin-frontLightReach)/2,
        frontLightHalfWidth, (frontLightOrigin+frontLightReach)/2),
      ground('rearSpillLeft', 3, 'rearLightLeftIntensity', -.378, .978, .166, .173),
      ground('rearSpillRight', 3, 'rearLightRightIntensity', .378, .978, .166, .173),
      body,
    ];
    for (const [side, name] of [[-1, 'Left'], [1, 'Right']]) {
      const rear = 'rearLight' + name + 'Intensity';
      parts.push(lamp(outside, side, 'rearGlow'+name, 4, rear, .102, .023));
      parts.push(lamp(outside, side, 'rearCore'+name, 5, rear, .033, .013));
    }
    const min = [Infinity, Infinity, Infinity];
    const max = [-Infinity, -Infinity, -Infinity];
    for (let i = 0; i < body.positions.length; i++) {
      const axis = i % 3;
      min[axis] = Math.min(min[axis], body.positions[i]);
      max[axis] = Math.max(max[axis], body.positions[i]);
    }
    geometry = Object.freeze({
      parts: parts.map((part) => part.finalize()),
      bodyPositions: body.positions,
      bodyBounds: { min, max },
    });
    return geometry;
  }

  globalThis.parkTrackMarkerGeometry = {
    config, defaultVisualState, visualState, markerLength, model, zoomScale,
    NavigationMarkerStartup, NavigationMarkerFlight, startupTiming,
  };
})();
