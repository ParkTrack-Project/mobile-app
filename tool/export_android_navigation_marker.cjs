'use strict';

// Export normalized geometry and GLSL, with no textures or camera-dependent data.
const fs = require('node:fs');
const path = require('node:path');
require('../web/navigation_marker_geometry.js');
const { markerShaderSources } = require('../web/navigation_marker.js');
const { defaultVisualState, visualState, model, zoomScale, markerLength, startupTiming } =
  globalThis.parkTrackMarkerGeometry;
const output = path.join(__dirname, '../third_party/yandex_mapkit-3.4.0/android/src/main/assets/parktrack_marker.bin');
const chunks = [];
function number(value, write) {
  const buffer = Buffer.alloc(write === 'writeUInt16BE' ? 2 : 4);
  buffer[write](value);
  chunks.push(buffer);
}
const int = (value) => number(value, 'writeInt32BE');
const float = (value) => number(value, 'writeFloatBE');
const short = (value) => number(value, 'writeUInt16BE');
function string(value) {
  const bytes = Buffer.from(value, 'utf8');
  short(bytes.length);
  chunks.push(bytes);
}

int(2); // Format version
for (const source of markerShaderSources({ rearSpillOpacity: 0.44 })) string(source);
const controls = Object.keys(defaultVisualState);
int(controls.length);
for (const name of controls) {
  string(name);
  float(defaultVisualState[name]);
  // The Web state validator also supplies the native animation bounds.
  float(visualState(defaultVisualState, { [name]: -100 })[name]);
  float(visualState(defaultVisualState, { [name]: 100 })[name]);
}
int(zoomScale.length);
for (const [zoom] of zoomScale) {
  float(zoom);
  float(markerLength(zoom));
}
const { parts, bodyBounds } = model();
for (const ms of Object.values(startupTiming)) int(ms);
for (const bound of [bodyBounds.min, bodyBounds.max]) {
  for (const coordinate of bound) float(coordinate);
}
int(parts.length);
for (const { kind, control, attached, positions, normals, uv, indices } of parts) {
  int(kind);
  int(controls.indexOf(control));
  int(attached ? 1 : 0);
  int(positions.length / 3);
  for (let i = 0; i < positions.length / 3; i++) {
    for (let j = 0; j < 3; j++) float(positions[i * 3 + j]);
    for (let j = 0; j < 3; j++) float(normals[i * 3 + j]);
    for (let j = 0; j < 2; j++) float(uv[i * 2 + j]);
  }
  int(indices.length);
  for (const index of indices) short(index);
}
const result = Buffer.concat(chunks);
if (process.argv.includes('--check')) {
  if (!fs.readFileSync(output).equals(result)) {
    throw new Error('Regenerate the Android marker with node tool/export_android_navigation_marker.cjs');
  }
} else {
  fs.mkdirSync(path.dirname(output), { recursive: true });
  fs.writeFileSync(output, result);
}
