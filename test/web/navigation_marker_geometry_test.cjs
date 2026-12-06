'use strict';

const assert = require('node:assert/strict');
const { execFileSync } = require('node:child_process');
const { readFileSync } = require('node:fs');
const path = require('node:path');
const test = require('node:test');
require('../../web/navigation_marker_geometry.js');
const geometry = globalThis.parkTrackMarkerGeometry;

test('Android packages the shared geometry at the previous GLB zoom curve', () => {
  const root = path.join(__dirname, '../..');
  execFileSync(process.execPath, ['tool/export_android_navigation_marker.cjs', '--check'], { cwd: root });
  const glb = readFileSync(path.join(root, 'assets/navigation_marker.glb'));
  const metadata = JSON.parse(glb.toString('utf8', 20, 20 + glb.readUInt32LE(12)));
  const native = readFileSync(path.join(root,
    'third_party/yandex_mapkit-3.4.0/android/src/main/assets/parktrack_marker.bin'));
  let offset = 4;
  const skipString = () => { offset += 2 + native.readUInt16BE(offset); };
  skipString();
  skipString();
  const controlCount = native.readInt32BE(offset);
  offset += 4;
  for (let i = 0; i < controlCount; i++) {
    skipString();
    offset += 12;
  }
  assert.equal(native.readInt32BE(offset), metadata.extras.zoomLengths.length);
  offset += 4;
  for (const [zoom, length] of metadata.extras.zoomLengths) {
    assert.equal(native.readFloatBE(offset), zoom);
    assert.equal(native.readFloatBE(offset + 4), Math.fround(length));
    offset += 8;
  }
  for (const ms of [1000, 1333, 1666, 1999, 2332, 2532, 3032]) {
    assert.equal(native.readInt32BE(offset), ms);
    offset += 4;
  }
});

test('restores the compact zoom curve and interpolates between its targets', () => {
  const baseline = [[10, 22.4], [12, 26.6], [13, 30.8], [14, 35],
    [15, 39.2], [16, 43.4], [17, 47.6], [18, 51.8]];
  for (const [zoom, length] of baseline) {
    assert.equal(geometry.markerLength(zoom), length);
  }
  assert.equal(geometry.markerLength(11),
    (geometry.markerLength(10) + geometry.markerLength(12)) / 2);
  assert.equal(geometry.markerLength(5), geometry.markerLength(10));
  assert.equal(geometry.markerLength(23), geometry.markerLength(18));
});

test('builds a reusable 3D body and separate mirrored lamps and ground effects', () => {
  const mesh = geometry.model();
  assert.equal(geometry.model(), mesh);
  const part = (id) => mesh.parts.find((candidate) => candidate.id === id);
  const body = part('body');
  const y = body.positions.filter((_, i) => i % 3 === 1);
  assert.ok(Math.max(...y) - Math.min(...y) > .25);
  for (const id of ['rearCore', 'rearGlow', 'rearSpill']) {
    const left = part(id + 'Left').positions;
    const right = part(id + 'Right').positions;
    assert.equal(left.length, right.length);
    for (let i = 0; i < left.length; i++) {
      const mirrored = id === 'rearSpill' ? i + (i % 6 < 3 ? 3 : -3) : i;
      assert.equal(left[i], i % 3 === 0 ? -right[mirrored] : right[mirrored]);
    }
  }
  for (const id of ['shadow', 'frontLight', 'rearSpillLeft', 'rearSpillRight']) {
    assert.ok(part(id).positions.every((value, i) => i % 3 !== 1 || value === 0));
  }
  const nose = Math.min(...body.positions.filter((_, i) => i % 3 === 2));
  const lightLength = part('frontLight').positions.filter((_, i) => i % 3 === 2);
  const origin = Math.max(...lightLength) - nose;
  for (const zoom of [17, 18]) {
    const setback = origin * geometry.markerLength(zoom);
    assert.ok(setback >= 9 && setback <= 10);
  }
  const reach = nose - Math.min(...lightLength);
  assert.ok(Math.abs(reach / .28 - 1.15) < .01);
  const width = Math.max(...part('frontLight').positions.filter((_, i) => i % 3 === 0));
  const oldOpening = Math.atan2(.36, .115 + .28);
  const opening = Math.atan2(width, origin + reach);
  assert.ok(opening >= 1.15 * oldOpening && opening <= 1.20 * oldOpening);
  assert.equal(mesh.parts.filter((part) => part.kind >= 3).length, 6);
});

test('supports independent continuous controls without changing geometry', () => {
  const defaults = geometry.defaultVisualState;
  assert.equal(defaults.frontLightIntensity, 1);
  assert.equal(defaults.internalLightIntensity, 1);
  assert.equal(defaults.rearLightLeftIntensity, 1);
  assert.equal(defaults.rearLightRightIntensity, 1);
  assert.equal(defaults.turnSignalLeftIntensity, 0);
  assert.equal(defaults.turnSignalRightIntensity, 0);
  const mesh = geometry.model();
  for (const key of Object.keys(defaults)) {
    const edit = key === 'headlightReach' ? .9 : .2;
    const state = geometry.visualState(defaults, { [key]: edit });
    for (const other of Object.keys(defaults)) {
      assert.equal(state[other], other === key ? edit : defaults[other]);
    }
  }
  const state = geometry.visualState(defaults, {
    frontLightIntensity: -.1, rearLightRightIntensity: 1.1, hoverHeight: NaN,
  });
  assert.equal(state.frontLightIntensity, 0);
  assert.equal(state.rearLightRightIntensity, 1);
  assert.equal(state.hoverHeight, defaults.hoverHeight);
  assert.equal(geometry.model(), mesh);
});
