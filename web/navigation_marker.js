/* ParkTrack's procedural renderer for the Web navigation overlay. */
(() => {
  'use strict';

  const { config, defaultVisualState, visualState, model, markerLength,
    NavigationMarkerStartup, NavigationMarkerFlight } =
    globalThis.parkTrackMarkerGeometry;
  const lightsOff = Object.freeze({
    frontLightIntensity: 0,
    internalLightIntensity: 0,
    rearLightLeftIntensity: 0,
    rearLightRightIntensity: 0,
    turnSignalLeftIntensity: 0,
    turnSignalRightIntensity: 0,
    brakeIntensity: 0,
  });

  class NavigationMarkerRoll {
    static angleLimit = Math.PI / 30;
    static duration = 240;
    #from = 0;
    #target = 0;
    #started = 0;

    retarget(requested, now) {
      const limit = NavigationMarkerRoll.angleLimit;
      const target = Math.max(-limit, Math.min(limit, requested));
      if (target === this.#target) return;
      this.#from = this.angle(now);
      this.#target = target;
      this.#started = now;
    }

    running(now) {
      return this.#from !== this.#target && now - this.#started < NavigationMarkerRoll.duration;
    }

    angle(now) {
      if (!this.running(now)) return this.#target;
      const t = Math.max(0, (now - this.#started) / NavigationMarkerRoll.duration);
      return this.#from + (this.#target - this.#from) * t * t * (3 - 2 * t);
    }
  }

  function createProgram(gl, vertex, fragment) {
    const program = gl.createProgram();
    for (const [type, source] of [[gl.VERTEX_SHADER, vertex], [gl.FRAGMENT_SHADER, fragment]]) {
      const shader = gl.createShader(type);
      gl.shaderSource(shader, source);
      gl.compileShader(shader);
      if (!gl.getShaderParameter(shader, gl.COMPILE_STATUS)) {
        throw new Error(gl.getShaderInfoLog(shader));
      }
      gl.attachShader(program, shader);
      gl.deleteShader(shader);
    }
    gl.linkProgram(program);
    if (!gl.getProgramParameter(program, gl.LINK_STATUS)) throw new Error(gl.getProgramInfoLog(program));
    return program;
  }

  function markerShaderSources({ rearSpillOpacity = 0.65 } = {}) {
    return [`
      attribute vec3 aPosition, aNormal;
      attribute vec2 aUv;
      uniform mat4 uViewProjection;
      uniform vec2 uAnchor, uHeading;
      uniform vec4 uCrop;
      uniform float uScale, uNorthSign;
      uniform vec2 uPitch, uRoll;
      uniform float uAttached, uRadius, uHeadlightReach;
      uniform float uBodyScale, uGroundLightScale;
      uniform mediump vec3 uViewDirection;
      uniform mediump float uHover, uKind;
      varying vec2 vUv;
      varying vec3 vNormal, vLocal;
      vec3 tilt(vec3 p) {
        p.yz = mat2(uPitch.x, uPitch.y, -uPitch.y, uPitch.x) * p.yz;
        p.xy = mat2(uRoll.x, uRoll.y, -uRoll.y, uRoll.x) * p.xy;
        return p;
      }
      void main() {
        float c = uHeading.x, s = uHeading.y;
        vec3 p = aPosition;
        vNormal = aNormal;
        if (uAttached > 0.5) {
          p.y -= ${config.clearance};
          float topDown = smoothstep(.45, .95, abs(uViewDirection.y));
          p *= mix(1.0, uBodyScale, mix(.55, 1.0, topDown));
          p = tilt(p);
          p.y += uHover;
          vNormal = tilt(aNormal);
        } else if (uKind == 1.0) {
          p.xz += aUv * (uRadius - 1.0);
        } else if (uKind == 2.0) {
          float source = ${config.frontLightOrigin} - ${config.pivot};
          float stretch = (${config.frontLightOrigin} + ${config.frontLightReach} * uHeadlightReach)
            / (${config.frontLightOrigin} + ${config.frontLightReach});
          p.x *= stretch;
          p.z = source + (p.z - source) * stretch;
          p.xz *= uGroundLightScale;
        } else if (uKind == 3.0) {
          p.xz *= uGroundLightScale;
        }
        vec3 offset = vec3(c*p.x - s*p.z, uNorthSign*(-s*p.x - c*p.z), p.y);
        gl_Position = uViewProjection * vec4(vec3(uAnchor, 0.0) + uScale*offset, 1.0);
        if (uAttached > 0.5 && uHover > 0.0) {
          vec4 ground = uViewProjection * vec4(uAnchor, 0.0, 1.0);
          vec4 lifted = ground + uViewProjection[2] * (uScale * uHover);
          if (ground.w > .0001 && lifted.w > .0001) {
            float y = ground.y / ground.w;
            float naturalLift = max(0.0, lifted.y / lifted.w - y);
            vec2 groundY = vec2(
              uViewProjection[0].y - y * uViewProjection[0].w,
              uViewProjection[1].y - y * uViewProjection[1].w
            ) * uScale / ground.w;
            float minimumLift = length(groundY) * uHover * 2.7;
            float facingDown = smoothstep(.35, .9, abs(uViewDirection.y));
            gl_Position.y += gl_Position.w * facingDown * max(0.0, minimumLift - naturalLift);
          }
        }
        gl_Position.xy = gl_Position.xy * uCrop.xy + gl_Position.w * uCrop.zw;
        vUv = aUv;
        vLocal = aPosition;
      }`, `
      precision mediump float;
      uniform float uKind, uStrength, uSoftness, uHover, uInternalIntensity;
      uniform float uBrakeIntensity;
      uniform vec3 uViewDirection;
      uniform vec2 uRearIntensity, uTurnSignalIntensity;
      varying vec2 vUv;
      varying vec3 vNormal, vLocal;
      void main() {
        const vec3 red = vec3(1.0, 0.15, 0.095);
        const vec3 amber = vec3(1.0, 0.666667, 0.0);
        float rearPower = vLocal.x < 0.0 ? uRearIntensity.x : uRearIntensity.y;
        float turnPower = vLocal.x < 0.0 ? uTurnSignalIntensity.x : uTurnSignalIntensity.y;
        vec3 lampColor = mix(red, amber, turnPower);
        float lampPower = turnPower > 0.0 ? turnPower : rearPower * (1.0 + .62*uBrakeIntensity);
        float r = length(vUv);
        float alpha = uStrength;
        vec3 color = lampColor;
        if (uKind == 0.0) {
          vec3 n = normalize(vNormal);
          const vec3 key = vec3(-0.42, 0.78, -0.46);
          float rear = smoothstep(0.18, 1.0, vUv.y);
          float bevel = smoothstep(1.05, 2.0, vUv.y);
          float lengthwise = clamp(vLocal.z + ${config.pivot}, 0.0, 1.0);
          float left = smoothstep(-0.025, 0.025, -vLocal.x);
          float across = vUv.x;
          vec3 view = normalize(uViewDirection);
          vec3 base = mix(vec3(.015, .32, .19), vec3(.029, .47, .265), left);
          // A broad reflection follows the curved roof from its ridge to the rim.
          // Its footprint follows the original Emerald satin reflection atlas.
          vec2 reflectionDelta = (vec2(lengthwise, across) - vec2(.40, .43)) / vec2(.27, .34);
          float reflection = exp(-dot(reflectionDelta, reflectionDelta)) * mix(.64, 1., left);
          float rim = pow(across, 8.0) * (1.0 - .50*lengthwise);
          float diffuse = max(dot(n, key), 0.0);
          float satin = pow(max(dot(n, normalize(key + view)), 0.0), 20.0);
          float fresnel = pow(1.0 - max(dot(n, view), 0.0), 3.0);
          vec3 reflected = mix(vec3(.027, .218, .145), vec3(.074, .205, .097), diffuse);
          vec3 roof = base * (.81 + .33*diffuse) + reflected * reflection;
          roof += vec3(.024, .123, .092) * satin * (1.0 - .48*lengthwise);
          roof += vec3(.044, .096, .092) * (rim*.50 + .75*fresnel);
          vec3 tail = mix(vec3(.018, .208, .127), vec3(.037, .331, .204), across);
          tail *= .79 + .45*diffuse;
          tail += vec3(.018, .083, .045) * (satin + .5*fresnel);
          color = mix(roof, tail, rear) * (1.0 - .30*bevel);
          // Add colored transmission to the shaded shell so reflections remain visible.
          float fromSource = lengthwise - ${config.frontLightOrigin};
          float diffusion = exp(-6.1*fromSource*fromSource - 4.0*vLocal.x*vLocal.x);
          float transmission = uInternalIntensity*diffusion*(1.0 - .45*rear)*(1.0 - .40*bevel);
          color += vec3(.088, .244, .145) * transmission * (1.0 - .23*reflection);
          vec2 lampDelta = (vec2(abs(vLocal.x), lengthwise) - vec2(.38, .97)) * vec2(12., 15.);
          vec3 lampTint = mix(vec3(.67, .10, .026), .67*amber, turnPower);
          color = mix(color, lampTint, .44*lampPower*exp(-dot(lampDelta,lampDelta)));
        } else if (uKind == 1.0) {
          color = vec3(.014, .028, .023);
          alpha *= (1.0-smoothstep(1.0-max(uSoftness,.01), 1.0, r)) *
            (1.0 - .29*r) / (1.0 + 2.0*max(0.0,uHover-${config.clearance}));
        } else if (uKind == 2.0) {
          // The ground fan starts behind the tip, giving it width at the nose.
          float travel = .5 * (1.0-vUv.y);
          float width = mix(.06, .98, travel);
          float lateral = abs(vUv.x);
          float coverage = 1.0-smoothstep(.36, 1.0, lateral/width);
          float center = 1.0-smoothstep(.10, 1.0, lateral/width);
          float falloff = exp(-1.32*travel) * (1.0-smoothstep(.41, 1.0, travel));
          color = mix(vec3(.85, .96, .91), vec3(.99, 1.0, .99), center);
          alpha *= coverage * smoothstep(0.0,.10,travel) * falloff * mix(.44,.93,center) /
            max(.75, 1.0 + 2.0*(uHover-${config.clearance}));
        } else if (uKind == 3.0) {
          alpha *= lampPower * ${rearSpillOpacity} * exp(-2.2*r*r) *
            (1.0-smoothstep(.35, 1.0, r)) / max(.75, 1.0 + 2.0*(uHover-${config.clearance}));
        } else if (uKind == 4.0) {
          alpha *= .5 * lampPower * pow(max(0.0, 1.0-abs(vUv.x)), 1.55) * sin(3.14159*vUv.y);
        } else {
          float cross = abs(vUv.x - .02);
          float core = 1.0-smoothstep(.22, .65, cross);
          color = mix(lampColor, mix(vec3(1.,.98,.93), vec3(1.,.91,.54), turnPower), core);
          alpha *= lampPower * (1.0-smoothstep(.78,1.0,abs(vUv.x))) *
            smoothstep(0.0,.065,vUv.y) * (1.0-smoothstep(.92,1.0,vUv.y));
        }
        alpha = clamp(alpha, 0.0, 1.0);
        gl_FragColor = vec4(color*alpha, alpha);
      }`];
  }

  function createMarkerProgram(gl) {
    return createProgram(gl, ...markerShaderSources());
  }

  class MarkerMesh {
    constructor(gl) {
      this.gl = gl;
      this.program = createMarkerProgram(gl);
      this.state = defaultVisualState;
      this.vao = gl.getExtension('OES_vertex_array_object');
      this.uniforms = Object.fromEntries([
        'uViewProjection', 'uAnchor', 'uHeading', 'uNorthSign', 'uScale', 'uCrop',
        'uViewDirection', 'uPitch', 'uRoll', 'uAttached', 'uHover', 'uKind', 'uRadius',
        'uBodyScale', 'uGroundLightScale',
        'uStrength', 'uSoftness', 'uRearIntensity', 'uTurnSignalIntensity', 'uInternalIntensity',
        'uBrakeIntensity', 'uHeadlightReach',
      ].map((name) => [name, gl.getUniformLocation(this.program, name)]));
      this.attributes = ['aPosition', 'aNormal', 'aUv'].map((name) =>
        gl.getAttribLocation(this.program, name));
      const upload = (target, stream) => {
        const buffer = gl.createBuffer();
        gl.bindBuffer(target, buffer);
        gl.bufferData(target, stream, gl.STATIC_DRAW);
        return buffer;
      };
      const priorVertex = gl.getParameter(gl.ARRAY_BUFFER_BINDING);
      const priorIndex = gl.getParameter(gl.ELEMENT_ARRAY_BUFFER_BINDING);
      const priorVao = this.vao && gl.getParameter(this.vao.VERTEX_ARRAY_BINDING_OES);
      this.parts = model().parts.map((part) => {
        const array = this.vao?.createVertexArrayOES();
        if (array) this.vao.bindVertexArrayOES(array);
        const buffers = [part.positions, part.normals, part.uv].map((stream) =>
          upload(gl.ARRAY_BUFFER, stream));
        const indices = upload(gl.ELEMENT_ARRAY_BUFFER, part.indices);
        if (array) this.bindAttributes(buffers);
        return { array, buffers, indices, count: part.indices.length,
          kind: part.kind, attached: part.attached, control: part.control };
      });
      this.vao?.bindVertexArrayOES(priorVao);
      gl.bindBuffer(gl.ARRAY_BUFFER, priorVertex);
      gl.bindBuffer(gl.ELEMENT_ARRAY_BUFFER, priorIndex);
    }

    get bounds() {
      const { bodyPitch, shadowRadius, hoverHeight, headlightReach } = this.state;
      const bodyRoll = this.displayedBodyRoll ?? this.state.bodyRoll;
      const tilted = bodyPitch !== 0 || bodyRoll !== 0;
      const stretch = (config.frontLightOrigin + config.frontLightReach * headlightReach) /
        (config.frontLightOrigin + config.frontLightReach);
      const side = Math.max(tilted ? .67 : .58, shadowRadius, config.frontLightHalfWidth * stretch);
      return {
        min: [-side, tilted ? Math.min(0, hoverHeight-.67) : 0,
          -Math.max(config.pivot+config.frontLightReach*headlightReach, shadowRadius-.11)],
        max: [side, hoverHeight + (tilted ? .67 : .31), Math.max(.67, shadowRadius+.11)],
      };
    }

    bindAttributes(buffers) {
      const { gl } = this;
      this.attributes.forEach((location, i) => {
        gl.bindBuffer(gl.ARRAY_BUFFER, buffers[i]);
        gl.enableVertexAttribArray(location);
        gl.vertexAttribPointer(location, i === 2 ? 2 : 3, gl.FLOAT, false, 0, 0);
      });
    }

    draw(matrix, x, y, scale, heading, northSign, crop = [1, 1, 0, 0], depthOnly = false) {
      const { gl, uniforms: u } = this;
      const state = this.state;
      const c = Math.cos(heading), s = Math.sin(heading);
      gl.useProgram(this.program);
      gl.uniformMatrix4fv(u.uViewProjection, false, matrix);
      gl.uniform2f(u.uAnchor, x, y);
      gl.uniform2f(u.uHeading, c, s);
      gl.uniform4fv(u.uCrop, crop);
      gl.uniform1f(u.uScale, scale);
      gl.uniform1f(u.uNorthSign, northSign);
      const east = -matrix[3], north = -matrix[7] * northSign, up = -matrix[11];
      const length = Math.hypot(east, north, up);
      if (length > 0) gl.uniform3f(u.uViewDirection,
        (c*east-s*north)/length, up/length, (-s*east-c*north)/length);
      else gl.uniform3f(u.uViewDirection, 0, 1, 0);
      gl.uniform2f(u.uPitch, Math.cos(state.bodyPitch), Math.sin(state.bodyPitch));
      const bodyRoll = this.displayedBodyRoll ?? state.bodyRoll;
      gl.uniform2f(u.uRoll, Math.cos(bodyRoll), Math.sin(bodyRoll));
      gl.uniform1f(u.uHover, state.hoverHeight);
      gl.uniform1f(u.uBodyScale, state.bodyScale);
      gl.uniform1f(u.uGroundLightScale, state.groundLightScale);
      gl.uniform1f(u.uRadius, state.shadowRadius);
      gl.uniform1f(u.uSoftness, state.shadowSoftness);
      gl.uniform2f(u.uRearIntensity, state.rearLightLeftIntensity, state.rearLightRightIntensity);
      gl.uniform2f(u.uTurnSignalIntensity, state.turnSignalLeftIntensity, state.turnSignalRightIntensity);
      gl.uniform1f(u.uInternalIntensity, state.internalLightIntensity);
      gl.uniform1f(u.uBrakeIntensity, state.brakeIntensity);
      gl.uniform1f(u.uHeadlightReach, state.headlightReach);
      const rearLighting = Math.max(state.rearLightLeftIntensity, state.rearLightRightIntensity,
        state.turnSignalLeftIntensity, state.turnSignalRightIntensity);
      gl.enable(gl.DEPTH_TEST);
      gl.depthFunc(gl.LEQUAL);
      gl.blendEquation(gl.FUNC_ADD);
      gl.blendFunc(gl.ONE, gl.ONE_MINUS_SRC_ALPHA);
      for (const part of this.parts) {
        const transparent = part.kind !== 0;
        if (part.kind >= 3 && rearLighting === 0) continue;
        const intensity = part.kind < 3 && part.control ? state[part.control] : 1;
        if (intensity === 0) continue;
        if (depthOnly && transparent) continue;
        if (transparent) gl.enable(gl.BLEND);
        else gl.disable(gl.BLEND);
        if (transparent) gl.disable(gl.CULL_FACE);
        else {
          gl.enable(gl.CULL_FACE);
          gl.cullFace(gl.BACK);
          gl.frontFace(northSign === 1 ? gl.CCW : gl.CW);
        }
        gl.depthMask(!transparent);
        gl.uniform1f(u.uKind, part.kind);
        gl.uniform1f(u.uStrength, intensity);
        gl.uniform1f(u.uAttached, part.attached ? 1 : 0);
        if (part.array) this.vao.bindVertexArrayOES(part.array);
        else {
          this.bindAttributes(part.buffers);
          gl.bindBuffer(gl.ELEMENT_ARRAY_BUFFER, part.indices);
        }
        gl.drawElements(gl.TRIANGLES, part.count, gl.UNSIGNED_SHORT, 0);
      }
      this.vao?.bindVertexArrayOES(null);
      gl.depthMask(true);
    }

    destroy() {
      const { gl } = this;
      for (const part of this.parts) {
        if (part.array) this.vao.deleteVertexArrayOES(part.array);
        gl.deleteBuffer(part.indices);
        for (const buffer of part.buffers) gl.deleteBuffer(buffer);
      }
      gl.deleteProgram(this.program);
    }
  }

  const samplesPerAxis = 4;

  function markerRect({ min, max }, matrix, x, y, scale, heading, north, width, height) {
    let left = Infinity, right = -Infinity, bottom = Infinity, top = -Infinity;
    const c = Math.cos(heading), s = Math.sin(heading);
    for (const lateral of [min[0], max[0]]) {
      for (const up of [min[1], max[1]]) {
        for (const rear of [min[2], max[2]]) {
          const wx = x + scale * (c*lateral - s*rear);
          const wy = y + scale * north * (-s*lateral - c*rear);
          const wz = scale * up;
          const w = matrix[3]*wx + matrix[7]*wy + matrix[11]*wz + matrix[15];
          if (w <= 0) return null;
          const px = width * (1 + (matrix[0]*wx + matrix[4]*wy + matrix[8]*wz + matrix[12])/w)/2;
          const py = height * (1 + (matrix[1]*wx + matrix[5]*wy + matrix[9]*wz + matrix[13])/w)/2;
          left = Math.min(left, px);
          right = Math.max(right, px);
          bottom = Math.min(bottom, py);
          top = Math.max(top, py);
        }
      }
    }
    left = Math.max(0, Math.floor(left)-1);
    bottom = Math.max(0, Math.floor(bottom)-1);
    return [left, bottom, Math.min(width, Math.ceil(right)+1)-left,
      Math.min(height, Math.ceil(top)+1)-bottom];
  }

  function bodyIsVisible(matrix, x, y, scale, heading, north, width, height, hover = config.clearance) {
    const { bodyBounds, bodyPositions } = model();
    const heightOffset = hover - config.clearance;
    const { min, max } = bodyBounds;
    const bounds = { min: [min[0], min[1] + heightOffset, min[2]],
      max: [max[0], max[1] + heightOffset, max[2]] };
    const rect = markerRect(bounds, matrix, x, y, scale, heading, north, width, height);
    if (rect && (rect[2] <= 0 || rect[3] <= 0)) return false;
    const c = Math.cos(heading), s = Math.sin(heading);
    // Test the actual mesh at viewport edges, where an empty corner of the
    // rectangular bounds can otherwise trigger the sequence offscreen.
    for (let i = 0; i < bodyPositions.length; i += 3) {
      const side = bodyPositions[i], rear = bodyPositions[i + 2];
      const wx = x + scale * (c*side - s*rear);
      const wy = y + scale * north * (-s*side - c*rear);
      const wz = scale * (bodyPositions[i + 1] + heightOffset);
      const w = matrix[3]*wx + matrix[7]*wy + matrix[11]*wz + matrix[15];
      const px = matrix[0]*wx + matrix[4]*wy + matrix[8]*wz + matrix[12];
      const py = matrix[1]*wx + matrix[5]*wy + matrix[9]*wz + matrix[13];
      if (w > 0 && Math.abs(px) < w && Math.abs(py) < w) return true;
    }
    return false;
  }

  class MarkerCoverage {
    constructor(gl) {
      this.gl = gl;
      this.framebuffer = gl.createFramebuffer();
      this.depth = gl.createRenderbuffer();
      this.color = gl.createTexture();
      this.limit = Math.min(1024, gl.getParameter(gl.MAX_TEXTURE_SIZE),
        gl.getParameter(gl.MAX_RENDERBUFFER_SIZE));
      this.program = createProgram(gl, `
        attribute vec2 aPosition;
        varying vec2 vUv;
        void main() {
          gl_Position = vec4(aPosition, 0.0, 1.0);
          vUv = aPosition * 0.5 + 0.5;
        }
      `, `
        precision mediump float;
        varying vec2 vUv;
        uniform sampler2D uColor;
        uniform vec2 uExtent, uTexel;
        void main() {
          vec2 uv = vUv * uExtent;
          gl_FragColor = 0.25 * (
            texture2D(uColor, uv + vec2(-uTexel.x, -uTexel.y)) +
            texture2D(uColor, uv + vec2( uTexel.x, -uTexel.y)) +
            texture2D(uColor, uv + vec2(-uTexel.x,  uTexel.y)) +
            texture2D(uColor, uv + vec2( uTexel.x,  uTexel.y)));
        }
      `);
      this.position = gl.getAttribLocation(this.program, 'aPosition');
      this.extent = gl.getUniformLocation(this.program, 'uExtent');
      this.texel = gl.getUniformLocation(this.program, 'uTexel');
      this.sampler = gl.getUniformLocation(this.program, 'uColor');
      this.vertices = gl.createBuffer();
      this.vao = gl.getExtension('OES_vertex_array_object');
      this.array = this.vao?.createVertexArrayOES();
      const oldBuffer = gl.getParameter(gl.ARRAY_BUFFER_BINDING);
      gl.bindBuffer(gl.ARRAY_BUFFER, this.vertices);
      gl.bufferData(gl.ARRAY_BUFFER, new Float32Array([-1, -1, 3, -1, -1, 3]), gl.STATIC_DRAW);
      if (this.array) {
        const previous = gl.getParameter(this.vao.VERTEX_ARRAY_BINDING_OES);
        this.vao.bindVertexArrayOES(this.array);
        gl.enableVertexAttribArray(this.position);
        gl.vertexAttribPointer(this.position, 2, gl.FLOAT, false, 0, 0);
        this.vao.bindVertexArrayOES(previous);
      }
      gl.bindBuffer(gl.ARRAY_BUFFER, oldBuffer);
    }

    draw(output, width, height, mesh, matrix, x, y, scale, heading, north) {
      const { gl } = this;
      const rect = markerRect(mesh.bounds, matrix, x, y, scale, heading, north, width, height);
      if (!rect || Math.max(rect[2], rect[3]) * samplesPerAxis > this.limit) {
        mesh.draw(matrix, x, y, scale, heading, north);
        return;
      }
      const [left, bottom, w, h] = rect;
      if (w <= 0 || h <= 0) return;
      gl.bindFramebuffer(gl.FRAMEBUFFER, this.framebuffer);
      const active = gl.getParameter(gl.ACTIVE_TEXTURE);
      gl.activeTexture(gl.TEXTURE0);
      const oldTexture = gl.getParameter(gl.TEXTURE_BINDING_2D);
      gl.bindTexture(gl.TEXTURE_2D, this.color);
      const tileWidth = w * samplesPerAxis;
      const tileHeight = h * samplesPerAxis;
      if (!this.size || Math.max(tileWidth, tileHeight) > this.size) {
        this.size = Math.min(this.limit, 2 ** Math.ceil(Math.log2(Math.max(tileWidth, tileHeight))));
        gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.LINEAR);
        gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.LINEAR);
        gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE);
        gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE);
        gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA, this.size, this.size, 0, gl.RGBA, gl.UNSIGNED_BYTE, null);
        gl.framebufferTexture2D(gl.FRAMEBUFFER, gl.COLOR_ATTACHMENT0, gl.TEXTURE_2D, this.color, 0);
        const previousDepth = gl.getParameter(gl.RENDERBUFFER_BINDING);
        gl.bindRenderbuffer(gl.RENDERBUFFER, this.depth);
        gl.renderbufferStorage(gl.RENDERBUFFER, gl.DEPTH_STENCIL, this.size, this.size);
        gl.framebufferRenderbuffer(gl.FRAMEBUFFER, gl.DEPTH_STENCIL_ATTACHMENT,
          gl.RENDERBUFFER, this.depth);
        gl.bindRenderbuffer(gl.RENDERBUFFER, previousDepth);
      }
      // The color attachment is about to become a render target.
      gl.bindTexture(gl.TEXTURE_2D, oldTexture);
      gl.viewport(0, 0, tileWidth, tileHeight);
      gl.clear(gl.COLOR_BUFFER_BIT | gl.DEPTH_BUFFER_BIT);
      mesh.draw(matrix, x, y, scale, heading, north,
        [width/w, height/h, (width-2*left-w)/w, (height-2*bottom-h)/h]);

      gl.bindFramebuffer(gl.FRAMEBUFFER, output);
      gl.viewport(left, bottom, w, h);
      gl.disable(gl.DEPTH_TEST);
      gl.disable(gl.CULL_FACE);
      gl.enable(gl.BLEND);
      gl.useProgram(this.program);
      gl.bindTexture(gl.TEXTURE_2D, this.color);
      gl.uniform1i(this.sampler, 0);
      gl.uniform2f(this.extent, tileWidth/this.size, tileHeight/this.size);
      gl.uniform2f(this.texel, 1/this.size, 1/this.size);
      if (this.array) this.vao.bindVertexArrayOES(this.array);
      else {
        gl.bindBuffer(gl.ARRAY_BUFFER, this.vertices);
        gl.enableVertexAttribArray(this.position);
        gl.vertexAttribPointer(this.position, 2, gl.FLOAT, false, 0, 0);
      }
      gl.drawArrays(gl.TRIANGLES, 0, 3);
      if (this.array) this.vao.bindVertexArrayOES(null);
      else gl.disableVertexAttribArray(this.position);
      gl.bindTexture(gl.TEXTURE_2D, oldTexture);
      gl.activeTexture(active);
      gl.viewport(0, 0, width, height);
    }

    destroy() {
      const { gl } = this;
      gl.deleteFramebuffer(this.framebuffer);
      gl.deleteRenderbuffer(this.depth);
      gl.deleteTexture(this.color);
      gl.deleteProgram(this.program);
      gl.deleteBuffer(this.vertices);
      if (this.array) this.vao.deleteVertexArrayOES(this.array);
    }
  }

  class ManeuverSignalLighting {
    static interval = 1000 / 3; // Two phases per flash at 90 flashes per minute.
    #key;
    #side;
    #started;

    update(command) {
      const [key, side] = Array.isArray(command) ? command : [];
      if (typeof key !== 'string' || (side !== 'left' && side !== 'right')) {
        const wasActive = this.#key !== undefined;
        this.#key = this.#side = this.#started = undefined;
        return wasActive;
      }
      if (key === this.#key && side === this.#side) return false;
      this.#started = undefined;
      this.#key = key;
      this.#side = side;
      return true;
    }

    apply(now, visual, startupOwnsLighting) {
      if (startupOwnsLighting || this.#key === undefined) return visual;
      this.#started ??= now;
      const phase = Math.floor((now - this.#started) / ManeuverSignalLighting.interval);
      const amber = phase % 2 === 0 ? 1 : 0;
      return this.#side === 'left'
        ? { ...visual, turnSignalLeftIntensity: amber, rearLightLeftIntensity: 0 }
        : { ...visual, turnSignalRightIntensity: amber, rearLightRightIntensity: 0 };
    }

    nextVisualChange(now) {
      if (this.#started === undefined) return Infinity;
      const interval = ManeuverSignalLighting.interval;
      const nextHalfCycle = Math.floor((now - this.#started) / interval) + 1;
      return this.#started + nextHalfCycle * interval;
    }

    get command() {
      return this.#key === undefined ? null : { key: this.#key, side: this.#side };
    }
  }

  // Fit the ground plane from ordinary YMapMarker positions. The fourth
  // sample supplies the perspective divide that an affine transform would miss.
  function overlayMatrix([origin, east, north, corner], width, height, tilt) {
    const ex = east.x - corner.x, ey = east.y - corner.y;
    const nx = north.x - corner.x, ny = north.y - corner.y;
    const dx = corner.x - east.x - north.x + origin.x;
    const dy = corner.y - east.y - north.y + origin.y;
    const determinant = ex * ny - ey * nx;
    if (Math.abs(determinant) < 1e-8) return null;
    const eastDepth = (dx * ny - dy * nx) / determinant;
    const northDepth = (ex * dy - ey * dx) / determinant;
    const eastX = east.x * (1 + eastDepth) - origin.x;
    const northX = north.x * (1 + northDepth) - origin.x;
    // The horizontal image axis is unchanged by pitch. Its metric scale
    // supplies the vertical projection of up in the camera's image plane.
    const horizontalScale = Math.hypot(eastX, northX) * width / height;
    const upY = horizontalScale * Math.sin(tilt);
    // Near top-down, maintain depth ordering where the pitch-based depth
    // estimate is unstable.
    const upDepth = tilt > 0.04
      ? -Math.hypot(eastDepth, northDepth) / Math.tan(tilt)
      : -horizontalScale / 2;
    // Depth in clip space is w - 1, so nearer fragments win the depth test.
    return new Float32Array([
      eastX, east.y * (1 + eastDepth) - origin.y, eastDepth, eastDepth,
      northX, north.y * (1 + northDepth) - origin.y, northDepth, northDepth,
      0, upY, upDepth, upDepth,
      origin.x, origin.y, 0, 1,
    ]);
  }

  const rendererCache = new WeakMap();

  function prepare(container) {
    let renderer = rendererCache.get(container);
    if (renderer) return renderer;
    const canvas = document.createElement('canvas');
    canvas.className = 'parktrack-navigation-overlay';
    canvas.setAttribute('aria-hidden', 'true');
    canvas.style.cssText = 'position:absolute;inset:0;width:100%;height:100%;pointer-events:none;z-index:1';
    renderer = {canvas, samples: [], disposed: false};
    rendererCache.set(container, renderer);
    const steps = [
      () => model(),
      () => {
        renderer.gl = canvas.getContext('webgl', { alpha: true, premultipliedAlpha: true });
        if (!renderer.gl) throw new Error('Navigation marker requires WebGL');
      },
      () => { renderer.mesh = new MarkerMesh(renderer.gl); },
      () => { renderer.coverage = new MarkerCoverage(renderer.gl); },
    ];
    const run = () => {
      if (renderer.disposed) return;
      try {
        steps.shift()?.();
        if (steps.length) {
          schedule();
          return;
        }
      } catch (error) {
        renderer.error = error;
      }
      renderer.changed?.();
    };
    const schedule = () => {
      if (window.requestIdleCallback) window.requestIdleCallback(run, { timeout: 100 });
      else requestAnimationFrame(() => setTimeout(run, 0));
    };
    schedule();
    return renderer;
  }

  function dispose(container) {
    const renderer = rendererCache.get(container);
    if (!renderer) return;
    rendererCache.delete(container);
    renderer.disposed = true;
    renderer.changed = null;
    renderer.mesh?.destroy();
    renderer.coverage?.destroy();
    renderer.canvas.remove();
  }

  function createOverlay(api, map, container, startup, onError, lightsEnabled = true, onLighting) {
    startup ??= new NavigationMarkerStartup();
    const flight = new NavigationMarkerFlight();
    const bodyRoll = new NavigationMarkerRoll();
    let skipStartupLights = !lightsEnabled;
    let independentTakeoffAt = null;
    let pausedAt = null;
    const elapsedTakeoff = (now) => skipStartupLights
      ? independentTakeoffAt === null ? -1 : now - independentTakeoffAt
      : startup.takeoffElapsed(now);
    const { projection } = map;
    const period = 2 * (projection.toWorldCoordinates([90, 0]).x -
      projection.toWorldCoordinates([-90, 0]).x);
    const northSign = Math.sign(projection.toWorldCoordinates([0, 1]).y -
      projection.toWorldCoordinates([0, 0]).y);
    const renderer = prepare(container);
    if (renderer.error) throw renderer.error;
    const { canvas } = renderer;
    canvas.style.visibility = 'hidden';

    const samples = [[0, 0], [1, 0], [0, 1], [1, 1]];
    // The map owns these invisible anchors until it is destroyed. Reusing them
    // avoids attaching four new SDK markers on every navigation session.
    const probes = renderer.samples;
    const sampleLength = 96;
    let point, samplePoint, sampleZoom;
    let unlitFrameSubmitted = false;
    let frame = null, timer = null;
    let destroyed = false;
    let heading = 0, fromHeading = 0, started = -Infinity;
    let visual = defaultVisualState;
    const brakeTransitionMs = 220;
    let brakeStarted = -Infinity;
    let brakeFrom = 0;
    const brakeAt = (now) => {
      const progress = Math.min(1, (now - brakeStarted) / brakeTransitionMs);
      return brakeFrom + (visual.brakeIntensity - brakeFrom) * progress;
    };
    const reachTransitionMs = 320;
    let reachStarted = -Infinity;
    let reachFrom = 1;
    const reachAt = (now) => {
      const progress = Math.min(1, (now - reachStarted) / reachTransitionMs);
      return reachFrom + (visual.headlightReach - reachFrom) * progress;
    };
    let landingCompleted;
    const maneuverSignal = new ManeuverSignalLighting();
    let lastLighting;
    let unlitVisual = visualState(visual, lightsOff);
    const turnMs = 150;

    function displayedHeading(now) {
      const t = Math.min(1, Math.max(0, (now - started) / turnMs));
      return fromHeading + (heading - fromHeading) * (1 - (1 - t) ** 3);
    }

    function finishLanding() {
      point = undefined;
      const finished = landingCompleted;
      landingCompleted = undefined;
      if (finished) queueMicrotask(finished);
    }

    function updateSamples(zoom) {
      const bucket = Math.floor(zoom);
      if (point === samplePoint && sampleZoom === bucket) return false;
      samplePoint = point;
      sampleZoom = bucket;
      const step = sampleLength * period / (256 * 2 ** bucket);
      samples.forEach(([east, north], index) => {
        const coordinates = projection.fromWorldCoordinates({
          x: point.x + east * step,
          y: point.y + north * step * northSign,
        });
        if (probes[index]) {
          probes[index].marker.update({ coordinates });
        } else {
          const element = document.createElement('div');
          element.style.cssText = 'width:0;height:0;pointer-events:none';
          element.setAttribute('aria-hidden', 'true');
          const marker = new api.YMapMarker({
            coordinates, disableRoundCoordinates: true,
          }, element);
          map.addChild(marker);
          probes[index] = {marker, element};
        }
      });
      return true;
    }

    function requestRender() {
      if (!destroyed && !document.hidden && frame === null) {
        frame = requestAnimationFrame(draw);
      }
    }

    function draw(now) {
      frame = null;
      clearTimeout(timer);
      if (!point || destroyed || document.hidden) return;
      if (flight.finished(now)) {
        finishLanding();
        return;
      }
      try {
        const { gl, mesh, coverage, error } = renderer;
        if (error) throw error;
        if (!coverage) return;
        if (unlitFrameSubmitted && startup.waitingForVisibility) {
          if (skipStartupLights) independentTakeoffAt ??= now;
          else startup.firstVisibleFrame(now);
        }
        const bounds = canvas.getBoundingClientRect();
        const ratio = window.devicePixelRatio || 1;
        const width = Math.round(bounds.width * ratio);
        const height = Math.round(bounds.height * ratio);
        if (!width || !height) return;
        if (canvas.width !== width) canvas.width = width;
        if (canvas.height !== height) canvas.height = height;
        gl.viewport(0, 0, width, height);
        gl.clear(gl.COLOR_BUFFER_BIT | gl.DEPTH_BUFFER_BIT);
        const zoom = map.zoom;
        const relocatingProbes = !samplePoint && probes.length === samples.length;
        const updated = updateSamples(zoom);
        if (updated) {
          requestRender();
          if (relocatingProbes) return;
        }
        if (probes.some(({element}) => !element.isConnected)) return;
        const screen = probes.map(({element}) => {
          const { left, top } = element.getBoundingClientRect();
          return {
            x: 2 * (left - bounds.left) / bounds.width - 1,
            y: 1 - 2 * (top - bounds.top) / bounds.height,
          };
        });
        const matrix = overlayMatrix(screen, width, height, map.tilt || 0);
        if (!matrix) return;
        const scale = markerLength(zoom) * 2 ** (sampleZoom - zoom) / sampleLength;
        const angle = displayedHeading(now) * Math.PI / 180;
        const takeoffElapsed = elapsedTakeoff(now);
        const brakeChanging = lightsEnabled && now < brakeStarted + brakeTransitionMs;
        const reachChanging = lightsEnabled && now < reachStarted + reachTransitionMs;
        const controls = brakeChanging || reachChanging ?
          { ...visual, brakeIntensity: brakeAt(now), headlightReach: reachAt(now) } : visual;
        const startupLighting = !lightsEnabled ? unlitVisual :
          flight.landing ? { ...controls, brakeIntensity: 0 } :
          skipStartupLights ? controls : startup.apply(now, controls);
        const startupOwnsLighting = !skipStartupLights && !flight.landing && startupLighting !== controls;
        const lightVisual = lightsEnabled ? maneuverSignal.apply(now, startupLighting,
          flight.landing || startupOwnsLighting) : unlitVisual;
        mesh.state = flight.apply(now, takeoffElapsed, lightVisual);
        mesh.displayedBodyRoll = bodyRoll.angle(now);
        coverage.draw(null, width, height, mesh, matrix, 0, 0, scale, angle, 1);
        const signal = lightsEnabled && !flight.landing && !startupOwnsLighting
          ? maneuverSignal.command : null;
        const {turnSignalLeftIntensity, turnSignalRightIntensity} = mesh.state;
        const phase = !signal ? 'inactive'
          : turnSignalLeftIntensity > 0 || turnSignalRightIntensity > 0 ? 'on' : 'off';
        const lighting = signal ? `${signal.key}/${signal.side}/${phase}` : null;
        if (lighting !== lastLighting) {
          if (lighting || lastLighting) {
            const brakeGain = 1 + .62 * mesh.state.brakeIntensity;
            onLighting?.({
              signalKey: signal?.key, side: signal?.side, phase,
              amber: [turnSignalLeftIntensity, turnSignalRightIntensity],
              red: [mesh.state.rearLightLeftIntensity * brakeGain,
                mesh.state.rearLightRightIntensity * brakeGain],
            });
          }
          lastLighting = lighting;
        }
        if (startup.waitingForVisibility && (!skipStartupLights || independentTakeoffAt === null) &&
            bodyIsVisible(matrix, 0, 0, scale, angle, 1, width, height, mesh.state.hoverHeight)) {
          canvas.style.visibility = '';
          unlitFrameSubmitted = true;
          // A second frame callback follows the browser's opportunity to
          // present the unlit frame. Never start from the drawing callback.
          requestRender();
        }
        const next = !lightsEnabled || flight.landing ? Infinity : startupOwnsLighting
          ? startup.nextVisualChange(now) : maneuverSignal.nextVisualChange(now);
        if (now < started + turnMs || next === now || flight.running(now, takeoffElapsed) ||
            bodyRoll.running(now) || ((brakeChanging || reachChanging) &&
              (skipStartupLights || (!startup.running && !startup.waitingForVisibility)))) requestRender();
        else if (Number.isFinite(next)) timer = setTimeout(requestRender, Math.max(0, next - now));
      } catch (error) {
        onError(error);
      }
    }

    const observer = new ResizeObserver(requestRender);
    const contextLost = () => {
      renderer.error = new Error('Navigation marker WebGL context lost');
      onError(renderer.error);
    };
    const visibilityChanged = () => {
      const now = performance.now();
      if (document.hidden) {
        pausedAt = now;
        if (flight.landing) finishLanding();
        startup.pause(now);
        if (startup.waitingForVisibility) unlitFrameSubmitted = false;
        if (frame !== null) cancelAnimationFrame(frame);
        frame = null;
        clearTimeout(timer);
      } else {
        if (pausedAt !== null && independentTakeoffAt !== null) independentTakeoffAt += now - pausedAt;
        pausedAt = null;
        startup.resume(now);
        requestRender();
      }
    };
    renderer.changed = requestRender;
    canvas.addEventListener('webglcontextlost', contextLost);
    container.appendChild(canvas);
    observer.observe(container);
    document.addEventListener('visibilitychange', visibilityChanged);

    return {
      startup,
      requestRender,
      headingAt: displayedHeading,
      setPosition(coordinates) {
        point = projection.toWorldCoordinates(coordinates);
        requestRender();
      },
      setHeading(degrees) {
        const now = performance.now();
        const delta = ((degrees - heading) % 360 + 540) % 360 - 180;
        if (point && delta === 0) return;
        fromHeading = point ? displayedHeading(now) : degrees;
        heading = fromHeading + (point ? ((degrees - fromHeading) % 360 + 540) % 360 - 180 : 0);
        started = now;
        requestRender();
      },
      setVisualState(update) {
        if (Object.keys(update).every((key) => update[key] === visual[key])) return;
        const previousBrake = visual.brakeIntensity;
        const previousReach = visual.headlightReach;
        const now = performance.now();
        const fromBrake = brakeAt(now);
        const fromReach = reachAt(now);
        visual = visualState(visual, update);
        if (visual.brakeIntensity !== previousBrake) {
          brakeFrom = fromBrake;
          brakeStarted = now;
        }
        if (visual.headlightReach !== previousReach) {
          reachFrom = fromReach;
          reachStarted = now;
        }
        if (Number.isFinite(update.bodyRoll)) bodyRoll.retarget(visual.bodyRoll, performance.now());
        unlitVisual = visualState(visual, lightsOff);
        requestRender();
      },
      setLightsEnabled(enabled) {
        if (lightsEnabled === enabled) return;
        lightsEnabled = enabled;
        const now = performance.now();
        if (!skipStartupLights && !startup.waitingForVisibility) {
          independentTakeoffAt = now - Math.max(0, startup.takeoffElapsed(now));
        }
        skipStartupLights = true;
        requestRender();
      },
      setManeuverSignal(command) {
        if (maneuverSignal.update(command) && lightsEnabled) requestRender();
      },
      beginLanding(completed) {
        if (!point || document.hidden || (!skipStartupLights && startup.running)) return false;
        const now = performance.now();
        if (!flight.land(now, elapsedTakeoff(now), lightsEnabled)) return false;
        landingCompleted = completed;
        maneuverSignal.update(null);
        requestRender();
        return true;
      },
      destroy() {
        flight.cancel();
        landingCompleted = undefined;
        destroyed = true;
        if (frame !== null) cancelAnimationFrame(frame);
        clearTimeout(timer);
        observer.disconnect();
        document.removeEventListener('visibilitychange', visibilityChanged);
        canvas.removeEventListener('webglcontextlost', contextLost);
        canvas.remove();
        renderer.changed = null;
      },
    };
  }

  if (typeof window !== 'undefined') {
    window.parkTrackNavigationMarker = { createOverlay, prepare, dispose, MarkerMesh, markerLength };
  } else {
    module.exports = { markerShaderSources, bodyIsVisible, overlayMatrix, NavigationMarkerRoll, ManeuverSignalLighting };
  }
})();
