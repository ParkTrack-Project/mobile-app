'use strict';

const assert = require('node:assert/strict');
const test = require('node:test');
require('../../web/navigation_marker_geometry.js');
const { bodyIsVisible, overlayMatrix } = require('../../web/navigation_marker.js');
const { NavigationMarkerStartup, defaultVisualState } = globalThis.parkTrackMarkerGeometry;

const lights = (state) => [
  state.turnSignalLeftIntensity, state.turnSignalRightIntensity,
  state.rearLightLeftIntensity, state.rearLightRightIntensity,
  state.frontLightIntensity, state.internalLightIntensity,
];
const off = [0, 0, 0, 0, 0, 0];
const amber = [1, 1, 0, 0, 0, 0];
const rear = [0, 0, 1, 1, 0, 0];
const ready = [0, 0, 1, 1, 1, 1];

test('a hidden tab does not consume either startup flash', () => {
  const startup = new NavigationMarkerStartup();
  startup.firstVisibleFrame(100);
  startup.pause(900);
  assert.deepEqual(lights(startup.apply(9000, defaultVisualState)), off);
  assert.equal(startup.nextVisualChange(9000), Infinity);
  startup.resume(9100);
  assert.deepEqual(lights(startup.apply(9799, defaultVisualState)), off);
  assert.deepEqual(lights(startup.apply(9800, defaultVisualState)), amber);
  assert.deepEqual(lights(startup.apply(10133, defaultVisualState)), off);
  assert.deepEqual(lights(startup.apply(10466, defaultVisualState)), amber);
});

test('overlay projection reproduces the rotated and tilted ground samples', () => {
  const ground = (x, y) => ({
    x: (0.2 + 0.27 * x + 0.11 * y) / (1 + 0.03 * x + 0.09 * y),
    y: (-0.1 - 0.15 * x + 0.2 * y) / (1 + 0.03 * x + 0.09 * y),
  });
  const anchors = [[0, 0], [1, 0], [0, 1], [1, 1]];
  const matrix = overlayMatrix(anchors.map(p => ground(...p)), 800, 600, 0.5);
  const x = 0.25, y = 0.6;
  const w = matrix[3] * x + matrix[7] * y + matrix[15];
  assert.ok(Math.abs((matrix[0] * x + matrix[4] * y + matrix[12]) / w - ground(x, y).x) < 1e-6);
  assert.ok(Math.abs((matrix[1] * x + matrix[5] * y + matrix[13]) / w - ground(x, y).y) < 1e-6);
  assert.ok(matrix[9] > 0);
  assert.ok(matrix[11] < 0);
});

test('startup lighting follows the exact boundaries from the first visible frame', () => {
  const startup = new NavigationMarkerStartup();
  assert.deepEqual(lights(startup.apply(20_000, defaultVisualState)), off);
  startup.firstVisibleFrame(30_000);
  for (const [ms, expected] of [
    [0, off], [1499.999, off], [1500, amber], [1832.999, amber],
    [1833, off], [2165.999, off], [2166, amber], [2498.999, amber],
    [2499, off], [2831.999, off], [2832, off],
    [2932, [0, 0, .5, .5, 0, 0]], [3032, rear], [3531.999, rear],
    [3532, ready], [4000, ready],
  ]) {
    const state = startup.apply(30_000 + ms, defaultVisualState);
    assert.deepEqual(lights(state), expected, `at ${ms} ms`);
    assert.equal(state.shadowOpacity, defaultVisualState.shadowOpacity);
    assert.equal(state.hoverHeight, defaultVisualState.hoverHeight);
    assert.equal(startup.running, ms < 3532);
  }
});

test('startup suppresses braking until the normal lighting state', () => {
  const startup = new NavigationMarkerStartup();
  startup.firstVisibleFrame(30_000);
  const braking = { ...defaultVisualState, brakeIntensity: 1 };
  assert.equal(startup.apply(33_531, braking).brakeIntensity, 0);
  assert.equal(startup.apply(33_532, braking).brakeIntensity, 1);
});

test('later visible frames and independent visual changes do not restart startup', () => {
  const startup = new NavigationMarkerStartup();
  startup.firstVisibleFrame(1_000);
  startup.firstVisibleFrame(1_600);
  const updatedVisuals = { ...defaultVisualState, hoverHeight: .2, frontLightIntensity: .8 };
  assert.deepEqual(lights(startup.apply(2_500, updatedVisuals)), amber);
  assert.equal(startup.apply(3_432, updatedVisuals).hoverHeight, .2);
  assert.strictEqual(startup.apply(4_532, updatedVisuals), updatedVisuals);
  startup.firstVisibleFrame(10_000);
  assert.strictEqual(startup.apply(10_000, updatedVisuals), updatedVisuals);
});

test('a destroyed session ignores late callbacks and a new session starts fresh', () => {
  const old = new NavigationMarkerStartup();
  old.firstVisibleFrame(100);
  old.cancel();
  old.firstVisibleFrame(1_000);
  assert.equal(old.running, false);
  assert.deepEqual(lights(old.apply(10_000, defaultVisualState)), off);

  const next = new NavigationMarkerStartup();
  assert.deepEqual(lights(next.apply(10_000, defaultVisualState)), off);
  next.firstVisibleFrame(10_001);
  assert.deepEqual(lights(next.apply(11_501, defaultVisualState)), amber);
});

test('an empty corner of the projected bounds does not count as a visible marker', () => {
  const clip = [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1];
  assert.equal(bodyIsVisible(clip, 0, 0, 1, 0, 1, 800, 600), true);
  assert.equal(bodyIsVisible(clip, 2, 0, 1, 0, 1, 800, 600), false);
  assert.equal(bodyIsVisible(clip, 1.4, -1.55, 1, 0, 1, 800, 600), false);
});

test('stable lighting phases only request the next absolute deadline', () => {
  const startup = new NavigationMarkerStartup();
  startup.firstVisibleFrame(10_000);
  assert.equal(startup.nextVisualChange(10_000), 11_500);
  assert.equal(startup.nextVisualChange(11_557), 11_833);
  assert.equal(startup.nextVisualChange(12_901), 12_901);
  assert.equal(startup.nextVisualChange(13_032), 13_532);
  startup.apply(13_532, defaultVisualState);
  assert.equal(startup.nextVisualChange(13_532), Infinity);
});
