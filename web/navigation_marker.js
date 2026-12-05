/* ParkTrack's local GLB renderer for the Yandex vector-layer camera. */
(() => {
  'use strict';

  const assetUrl = new URL('assets/assets/navigation_marker.glb', document.currentScript.src);
  assetUrl.search = new URL(document.currentScript.src).search;
  let asset;

  async function readModel(bytes) {
    const header = new DataView(bytes);
    const jsonLength = header.getUint32(12, true);
    const json = JSON.parse(new TextDecoder().decode(new Uint8Array(bytes, 20, jsonLength)));
    const dataStart = 28 + jsonLength;
    function read(index, Type, components) {
      const accessor = json.accessors[index];
      return new Type(bytes, dataStart + json.bufferViews[accessor.bufferView].byteOffset,
        accessor.count * components);
    }
    const images = await Promise.all(json.images.map(({ bufferView, mimeType }) => {
      const { byteOffset, byteLength } = json.bufferViews[bufferView];
      const image = new Uint8Array(bytes, dataStart + byteOffset, byteLength);
      return createImageBitmap(new Blob([image], { type: mimeType }), {
        colorSpaceConversion: 'none',
        premultiplyAlpha: 'none',
      });
    }));
    const positionBounds = json.meshes.flatMap(({ primitives }) => primitives.map((part) =>
      json.accessors[part.attributes.POSITION]));
    const axes = [0, 1, 2];
    return {
      scale: json.extras.zoomLengths,
      bounds: {
        min: axes.map((i) => Math.min(...positionBounds.map(({ min }) => min[i]))),
        max: axes.map((i) => Math.max(...positionBounds.map(({ max }) => max[i]))),
      },
      parts: json.meshes.flatMap((mesh) => mesh.primitives.map((part) => {
        const material = json.materials[part.material];
        return {
          positions: read(part.attributes.POSITION, Float32Array, 3),
          normals: read(part.attributes.NORMAL, Float32Array, 3),
          uv: read(part.attributes.TEXCOORD_0, Float32Array, 2),
          indices: read(part.indices, Uint16Array, 1),
          texture: images[json.textures[material.pbrMetallicRoughness.baseColorTexture.index].source],
          material,
        };
      })),
    };
  }

  function loadModel() {
    return asset ??= fetch(assetUrl).then((response) => {
      if (!response.ok) throw new Error(`Navigation model request failed (${response.status})`);
      return response.arrayBuffer();
    }).then(readModel).catch((error) => {
      asset = null;
      throw error;
    });
  }

  function markerLength(scale, zoom) {
    for (let i = 1; i < scale.length; i++) {
      if (zoom <= scale[i][0]) {
        const [start, length] = scale[i - 1];
        const [end, nextLength] = scale[i];
        return length + (nextLength - length) * Math.max(0, (zoom - start) / (end - start));
      }
    }
    return scale.at(-1)[1];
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

  function createMarkerProgram(gl) {
    return createProgram(gl, `
      attribute vec3 aPosition, aNormal;
      attribute vec2 aUv;
      uniform mat4 uViewProjection;
      uniform vec2 uAnchor, uHeading;
      uniform vec4 uCrop;
      uniform float uScale, uNorthSign;
      varying vec2 vUv;
      varying vec3 vNormal;
      void main() {
        float c = uHeading.x, s = uHeading.y;
        vec3 offset = vec3(c*aPosition.x - s*aPosition.z,
          uNorthSign*(-s*aPosition.x - c*aPosition.z), aPosition.y);
        gl_Position = uViewProjection * vec4(vec3(uAnchor, 0.0) + uScale*offset, 1.0);
        gl_Position.xy = gl_Position.xy * uCrop.xy + gl_Position.w * uCrop.zw;
        vUv = aUv;
        vNormal = aNormal;
      }`, `
      precision mediump float;
      uniform float uSatin, uPremultiplied;
      uniform sampler2D uMaterial;
      varying vec2 vUv;
      varying vec3 vNormal;
      void main() {
        float key = max(0.0, dot(normalize(vNormal), normalize(vec3(-0.5, 1.0, -0.5))));
        vec4 tint = texture2D(uMaterial, vUv);
        vec3 srgb = tint.rgb * pow(1.0 + uSatin*(key - 0.65), 1.0/2.4);
        gl_FragColor = vec4(srgb*mix(tint.a, 1.0, uPremultiplied), tint.a);
      }`);
  }

  class MarkerMesh {
    constructor(gl, model) {
      this.gl = gl;
      this.program = createMarkerProgram(gl);
      this.scale = model.scale;
      this.bounds = model.bounds;
      this.vao = gl.getExtension('OES_vertex_array_object');
      this.uniforms = Object.fromEntries([
        'uViewProjection', 'uAnchor', 'uHeading', 'uNorthSign', 'uScale', 'uSatin',
        'uMaterial', 'uPremultiplied', 'uCrop',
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
      const priorTexture = gl.getParameter(gl.TEXTURE_BINDING_2D);
      this.parts = model.parts.map((part) => {
        const array = this.vao?.createVertexArrayOES();
        if (array) this.vao.bindVertexArrayOES(array);
        const buffers = [part.positions, part.normals, part.uv].map((stream) =>
          upload(gl.ARRAY_BUFFER, stream));
        const indices = upload(gl.ELEMENT_ARRAY_BUFFER, part.indices);
        if (array) this.bindAttributes(buffers);
        const texture = gl.createTexture();
        gl.bindTexture(gl.TEXTURE_2D, texture);
        gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.LINEAR_MIPMAP_LINEAR);
        gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.LINEAR);
        gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE);
        gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE);
        gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA, gl.RGBA, gl.UNSIGNED_BYTE, part.texture);
        gl.generateMipmap(gl.TEXTURE_2D);
        return { array, buffers, indices, texture, count: part.indices.length, material: part.material };
      });
      this.vao?.bindVertexArrayOES(priorVao);
      gl.bindBuffer(gl.ARRAY_BUFFER, priorVertex);
      gl.bindBuffer(gl.ELEMENT_ARRAY_BUFFER, priorIndex);
      gl.bindTexture(gl.TEXTURE_2D, priorTexture);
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
      gl.useProgram(this.program);
      gl.uniformMatrix4fv(u.uViewProjection, false, matrix);
      gl.uniform2f(u.uAnchor, x, y);
      gl.uniform2f(u.uHeading, Math.cos(heading), Math.sin(heading));
      gl.uniform4fv(u.uCrop, crop);
      gl.uniform1f(u.uScale, scale);
      gl.uniform1f(u.uNorthSign, northSign);
      gl.enable(gl.DEPTH_TEST);
      gl.depthFunc(gl.LEQUAL);
      gl.blendEquation(gl.FUNC_ADD);
      gl.blendFunc(gl.ONE, gl.ONE_MINUS_SRC_ALPHA);
      const activeTexture = gl.getParameter(gl.ACTIVE_TEXTURE);
      gl.activeTexture(gl.TEXTURE0);
      const priorTexture = gl.getParameter(gl.TEXTURE_BINDING_2D);
      gl.uniform1i(u.uMaterial, 0);
      for (const part of this.parts) {
        const transparent = part.material.alphaMode === 'BLEND';
        if (depthOnly && transparent) continue;
        if (transparent) gl.enable(gl.BLEND);
        else gl.disable(gl.BLEND);
        if (part.material.doubleSided) gl.disable(gl.CULL_FACE);
        else {
          gl.enable(gl.CULL_FACE);
          gl.cullFace(gl.BACK);
          gl.frontFace(northSign === 1 ? gl.CCW : gl.CW);
        }
        gl.depthMask(!transparent);
        gl.uniform1f(u.uSatin, part.material.pbrMetallicRoughness.roughnessFactor ? 0.16 : 0);
        gl.uniform1f(u.uPremultiplied, part.material.extras?.premultipliedAlpha ? 1 : 0);
        gl.bindTexture(gl.TEXTURE_2D, part.texture);
        if (part.array) this.vao.bindVertexArrayOES(part.array);
        else {
          this.bindAttributes(part.buffers);
          gl.bindBuffer(gl.ELEMENT_ARRAY_BUFFER, part.indices);
        }
        gl.drawElements(gl.TRIANGLES, part.count, gl.UNSIGNED_SHORT, 0);
      }
      this.vao?.bindVertexArrayOES(null);
      gl.depthMask(true);
      gl.bindTexture(gl.TEXTURE_2D, priorTexture);
      gl.activeTexture(activeTexture);
    }

    destroy() {
      const { gl } = this;
      for (const part of this.parts) {
        if (part.array) this.vao.deleteVertexArrayOES(part.array);
        gl.deleteBuffer(part.indices);
        gl.deleteTexture(part.texture);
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
      // Preserve the map layer's full-resolution depth attachment. Only
      // color coverage needs extra samples, and only in the marker's tile.
      gl.colorMask(false, false, false, false);
      mesh.draw(matrix, x, y, scale, heading, north, undefined, true);
      gl.colorMask(true, true, true, true);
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

  function createLayer(api, map) {
    const { projection } = map;
    const period = 2 * (projection.toWorldCoordinates([90, 0]).x -
      projection.toWorldCoordinates([-90, 0]).x);
    const northSign = Math.sign(projection.toWorldCoordinates([0, 1]).y -
      projection.toWorldCoordinates([0, 0]).y);
    let instance;
    let point;
    let heading = 0;
    let fromHeading = 0;
    let started = 0;
    const turnMs = 150;
    function displayedHeading(now) {
      const t = Math.min(1, Math.max(0, (now - started) / turnMs));
      return fromHeading + (heading - fromHeading) * (1 - (1 - t) ** 3);
    }

    class VectorLayer {
      constructor(gl, { requestRender }) {
        this.gl = gl;
        this.requestRender = requestRender;
        this.framebuffer = gl.createFramebuffer();
        this.color = gl.createTexture();
        this.depth = gl.getExtension('WEBGL_depth_texture') ? gl.createTexture() : null;
        this.depthBuffer = this.depth ? null : gl.createRenderbuffer();
        this.vao = gl.getExtension('OES_vertex_array_object');
        instance = this;
        loadModel().then((model) => {
          if (instance !== this) return;
          this.model = model;
          requestRender();
        }).catch((error) => console.error('ParkTrack navigation model:', error));
      }

      resize(width, height) {
        if (width === this.width && height === this.height) return;
        this.width = width;
        this.height = height;
        const { gl } = this;
        const oldTexture = gl.getParameter(gl.TEXTURE_BINDING_2D);
        const attach = (texture, attachment, format, type, filter) => {
          gl.bindTexture(gl.TEXTURE_2D, texture);
          gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, filter);
          gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, filter);
          gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE);
          gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE);
          gl.texImage2D(gl.TEXTURE_2D, 0, format, width, height, 0, format, type, null);
          gl.framebufferTexture2D(gl.FRAMEBUFFER, attachment, gl.TEXTURE_2D, texture, 0);
        };
        attach(this.color, gl.COLOR_ATTACHMENT0, gl.RGBA, gl.UNSIGNED_BYTE, gl.LINEAR);
        if (this.depth) {
          attach(this.depth, gl.DEPTH_ATTACHMENT, gl.DEPTH_COMPONENT, gl.UNSIGNED_INT, gl.NEAREST);
        } else {
          const oldBuffer = gl.getParameter(gl.RENDERBUFFER_BINDING);
          gl.bindRenderbuffer(gl.RENDERBUFFER, this.depthBuffer);
          gl.renderbufferStorage(gl.RENDERBUFFER, gl.DEPTH_COMPONENT16, width, height);
          gl.framebufferRenderbuffer(gl.FRAMEBUFFER, gl.DEPTH_ATTACHMENT,
            gl.RENDERBUFFER, this.depthBuffer);
          gl.bindRenderbuffer(gl.RENDERBUFFER, oldBuffer);
        }
        gl.bindTexture(gl.TEXTURE_2D, oldTexture);
      }

      render({ size, worlds }) {
        const { gl } = this;
        const width = size.x ?? size.width;
        const height = size.y ?? size.height;
        const oldFramebuffer = gl.getParameter(gl.FRAMEBUFFER_BINDING);
        const oldViewport = gl.getParameter(gl.VIEWPORT);
        const oldVao = this.vao && gl.getParameter(this.vao.VERTEX_ARRAY_BINDING_OES);
        const oldArrayBuffer = gl.getParameter(gl.ARRAY_BUFFER_BINDING);
        gl.bindFramebuffer(gl.FRAMEBUFFER, this.framebuffer);
        try {
          this.resize(width, height);
          gl.viewport(0, 0, width, height);
          gl.disable(gl.SCISSOR_TEST);
          gl.disable(gl.STENCIL_TEST);
          gl.colorMask(true, true, true, true);
          gl.depthMask(true);
          gl.clearColor(0, 0, 0, 0);
          gl.clearDepth(1);
          gl.clear(gl.COLOR_BUFFER_BIT | gl.DEPTH_BUFFER_BIT);
          if (this.model && point) {
            this.mesh ??= new MarkerMesh(gl, this.model);
            this.coverage ??= new MarkerCoverage(gl);
            const zoom = map.zoom;
            const scale = markerLength(this.mesh.scale, zoom) * period / (256 * 2**zoom);
            const now = performance.now();
            const angle = displayedHeading(now) * Math.PI / 180;
            for (const { lookAt, viewProjMatrix } of worlds) {
              this.coverage.draw(this.framebuffer, width, height, this.mesh, viewProjMatrix,
                point.x - lookAt.x, point.y - lookAt.y,
                scale, angle, northSign);
            }
            if (now < started + turnMs) this.requestRender();
          }
        } finally {
          this.vao?.bindVertexArrayOES(oldVao);
          gl.bindBuffer(gl.ARRAY_BUFFER, oldArrayBuffer);
          gl.bindFramebuffer(gl.FRAMEBUFFER, oldFramebuffer);
          gl.viewport(...oldViewport);
        }
        return this.depth ? { color: this.color, depth: this.depth } : { color: this.color };
      }

      destroy() {
        if (instance === this) instance = null;
        this.mesh?.destroy();
        this.coverage?.destroy();
        this.gl.deleteTexture(this.color);
        this.gl.deleteTexture(this.depth);
        this.gl.deleteRenderbuffer(this.depthBuffer);
        this.gl.deleteFramebuffer(this.framebuffer);
      }
    }

    const layer = new api.YMapLayer({
      id: 'parktrack-navigation-model',
      type: 'custom',
      zIndex: 40,
      implementation: ({ effectiveMode }) => effectiveMode === 'vector' ? VectorLayer : undefined,
    });
    map.addChild(layer);
    return {
      setPosition(coordinates) {
        point = projection.toWorldCoordinates(coordinates);
        instance?.requestRender();
      },
      setHeading(degrees) {
        const now = performance.now();
        const delta = ((degrees - heading) % 360 + 540) % 360 - 180;
        if (point && delta === 0) return;
        fromHeading = point ? displayedHeading(now) : degrees;
        heading = fromHeading + (point ? ((degrees - fromHeading) % 360 + 540) % 360 - 180 : 0);
        started = now;
        instance?.requestRender();
      },
      destroy() { map.removeChild(layer); },
    };
  }

  window.parkTrackNavigationMarker = { createLayer, MarkerMesh, loadModel, markerLength };
})();
