'use strict';

const assert = require('node:assert/strict');
const { execFileSync } = require('node:child_process');
const { readFileSync } = require('node:fs');
const path = require('node:path');
const test = require('node:test');
require('../../web/navigation_marker_geometry.js');
const geometry = globalThis.parkTrackMarkerGeometry;

test('Android packages the shared geometry and keeps the already enlarged GLB zoom curve', () => {
  const root = path.join(__dirname, '../..');
  execFileSync(process.execPath, ['tool/export_android_navigation_marker.cjs', '--check'], { cwd: root });
  const glb = readFileSync(path.join(root, 'assets/navigation_marker.glb'));
  const metadata = JSON.parse(glb.toString('utf8', 20, 20 + glb.readUInt32LE(12)));
  assert.deepEqual(geometry.zoomScale, metadata.extras.zoomLengths);
});

test('keeps the existing zoom curve and increases every target by 40 percent', () => {
  const baseline = [[10, 22.4], [12, 26.6], [13, 30.8], [14, 35],
    [15, 39.2], [16, 43.4], [17, 47.6], [18, 51.8]];
  for (const [zoom, length] of baseline) {
    assert.ok(Math.abs(geometry.markerLength(zoom) - length * 1.4) < 1e-8);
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
  for (const id of ['rearCore', 'rearGlow', 'turnSignal']) {
    const left = part(id + 'Left').positions;
    const right = part(id + 'Right').positions;
    assert.equal(left.length, right.length);
    for (let i = 0; i < left.length; i++) {
      assert.equal(left[i], i % 3 === 0 ? -right[i] : right[i]);
    }
  }
  for (const id of ['shadow', 'frontLight', 'rearSpillLeft', 'rearSpillRight']) {
    assert.ok(part(id).positions.every((value, i) => i % 3 !== 1 || value === 0));
  }
  const nose = Math.min(...body.positions.filter((_, i) => i % 3 === 2));
  const reach = nose - Math.min(...part('frontLight').positions.filter((_, i) => i % 3 === 2));
  assert.ok(reach >= .40 && reach <= .44);
});

test('supports independent continuous controls without changing geometry', () => {
  const defaults = geometry.defaultVisualState;
  assert.equal(defaults.frontLightIntensity, 1);
  assert.equal(defaults.rearLightLeftIntensity, 1);
  assert.equal(defaults.rearLightRightIntensity, 1);
  assert.equal(defaults.turnSignalLeftIntensity, 0);
  assert.equal(defaults.turnSignalRightIntensity, 0);
  const mesh = geometry.model();
  for (const key of Object.keys(defaults)) {
    const state = geometry.visualState(defaults, { [key]: .2 });
    for (const other of Object.keys(defaults)) {
      assert.equal(state[other], other === key ? .2 : defaults[other]);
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
