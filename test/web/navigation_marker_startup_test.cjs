'use strict';

const assert = require('node:assert/strict');
const test = require('node:test');
require('../../web/navigation_marker_geometry.js');
const { bodyIsVisible } = require('../../web/navigation_marker.js');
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

test('startup lighting follows the exact boundaries from the first visible frame', () => {
  const startup = new NavigationMarkerStartup();
  assert.deepEqual(lights(startup.apply(20_000, defaultVisualState)), off);
  startup.firstVisibleFrame(30_000);
  for (const [ms, expected] of [
    [0, off], [499.999, off], [500, amber], [832.999, amber],
    [833, off], [1165.999, off], [1166, amber], [1498.999, amber],
    [1499, off], [1831.999, off], [1832, off],
    [1932, [0, 0, .5, .5, 0, 0]], [2032, rear], [2364.999, rear],
    [2365, ready], [3000, ready],
  ]) {
    const state = startup.apply(30_000 + ms, defaultVisualState);
    assert.deepEqual(lights(state), expected, `at ${ms} ms`);
    assert.equal(state.shadowOpacity, defaultVisualState.shadowOpacity);
    assert.equal(state.hoverHeight, defaultVisualState.hoverHeight);
    assert.equal(startup.running, ms < 2365);
  }
});

test('later visible frames and independent visual changes do not restart startup', () => {
  const startup = new NavigationMarkerStartup();
  startup.firstVisibleFrame(1_000);
  startup.firstVisibleFrame(1_600);
  const updatedVisuals = { ...defaultVisualState, hoverHeight: .2, frontLightIntensity: .8 };
  assert.deepEqual(lights(startup.apply(1_600, updatedVisuals)), amber);
  assert.equal(startup.apply(2_932, updatedVisuals).hoverHeight, .2);
  assert.strictEqual(startup.apply(3_365, updatedVisuals), updatedVisuals);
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
  assert.deepEqual(lights(next.apply(10_501, defaultVisualState)), amber);
});

test('an empty corner of the projected bounds does not count as a visible marker', () => {
  const clip = [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1];
  assert.equal(bodyIsVisible(clip, 0, 0, 1, 0, 1, 800, 600), true);
  assert.equal(bodyIsVisible(clip, 2, 0, 1, 0, 1, 800, 600), false);
  assert.equal(bodyIsVisible(clip, 1.4, -1.55, 1, 0, 1, 800, 600), false);
});
