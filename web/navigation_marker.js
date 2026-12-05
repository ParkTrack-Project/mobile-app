/* ParkTrack's local GLB renderer for the Yandex vector-layer camera. */
(() => {
  'use strict';

  const assetUrl = new URL('assets/assets/navigation_marker.glb', document.currentScript.src);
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
    return {
      scale: json.extras.zoomLengths,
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

  function createProgram(gl) {
    const vertex = `
      attribute vec3 aPosition, aNormal;
      attribute vec2 aUv;
      uniform mat4 uViewProjection;
      uniform vec2 uAnchor, uHeading;
      uniform float uScale, uNorthSign;
      varying vec2 vUv;
      varying vec3 vNormal;
      void main() {
        float c = uHeading.x, s = uHeading.y;
        vec3 offset = vec3(c*aPosition.x - s*aPosition.z,
          uNorthSign*(-s*aPosition.x - c*aPosition.z), aPosition.y);
        gl_Position = uViewProjection * vec4(vec3(uAnchor, 0.0) + uScale*offset, 1.0);
        vUv = aUv;
        vNormal = aNormal;
      }`;
    const fragment = `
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
      }`;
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

  class MarkerMesh {
    constructor(gl, model) {
      this.gl = gl;
      this.program = createProgram(gl);
      this.scale = model.scale;
      this.vao = gl.getExtension('OES_vertex_array_object');
      this.uniforms = Object.fromEntries([
        'uViewProjection', 'uAnchor', 'uHeading', 'uNorthSign', 'uScale', 'uSatin',
        'uMaterial', 'uPremultiplied',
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
        gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.LINEAR);
        gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.LINEAR);
        gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE);
        gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE);
        gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA, gl.RGBA, gl.UNSIGNED_BYTE, part.texture);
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

    draw(matrix, x, y, scale, heading, northSign) {
      const { gl, uniforms: u } = this;
      gl.useProgram(this.program);
      gl.uniformMatrix4fv(u.uViewProjection, false, matrix);
      gl.uniform2f(u.uAnchor, x, y);
      gl.uniform2f(u.uHeading, Math.cos(heading), Math.sin(heading));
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
        const oldVao = this.mesh?.vao && gl.getParameter(this.mesh.vao.VERTEX_ARRAY_BINDING_OES);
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
            const zoom = map.zoom;
            const scale = markerLength(this.mesh.scale, zoom) * period / (256 * 2**zoom);
            const now = performance.now();
            const angle = displayedHeading(now) * Math.PI / 180;
            for (const { lookAt, viewProjMatrix } of worlds) {
              this.mesh.draw(viewProjMatrix, point.x - lookAt.x, point.y - lookAt.y,
                scale, angle, northSign);
            }
            if (now < started + turnMs) this.requestRender();
          }
        } finally {
          this.mesh?.vao?.bindVertexArrayOES(oldVao ?? null);
          gl.bindFramebuffer(gl.FRAMEBUFFER, oldFramebuffer);
          gl.viewport(...oldViewport);
        }
        return this.depth ? { color: this.color, depth: this.depth } : { color: this.color };
      }

      destroy() {
        if (instance === this) instance = null;
        this.mesh?.destroy();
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
