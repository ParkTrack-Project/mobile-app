'use strict';

const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const test = require('node:test');
const vm = require('node:vm');
require('../../web/navigation_marker_geometry.js');
const { NavigationMarkerStartup, defaultVisualState, startupTiming } = globalThis.parkTrackMarkerGeometry;
const { ManeuverSignalLighting } = require('../../web/navigation_marker.js');

test('maneuver lamps wait for startup and preserve the other rear light', () => {
  const signal = new ManeuverSignalLighting();
  const startup = new NavigationMarkerStartup();
  startup.firstVisibleFrame(0);
  signal.update(['switchback', 'left']);
  const at = (ms) => {
    const base = startup.apply(ms, defaultVisualState);
    return signal.apply(ms, base, base !== defaultVisualState);
  };
  const end = startupTiming.end;
  assert.equal(at(end - 1).turnSignalLeftIntensity, 0);
  assert.equal(at(end).turnSignalLeftIntensity, 1);
  assert.equal(at(end).rearLightLeftIntensity, 0);
  assert.equal(at(end).rearLightRightIntensity, 1);
  assert.equal(signal.nextVisualChange(end), end + 1000 / 3);
  assert.equal(signal.update(['switchback', 'left']), false);
  assert.equal(at(end + 332).turnSignalLeftIntensity, 1);
  assert.equal(at(end + 334).turnSignalLeftIntensity, 0);
  assert.equal(at(end + 334).rearLightLeftIntensity, 0);
  assert.equal(at(end + 667).turnSignalLeftIntensity, 1);
  assert.equal(at(end + 3334).turnSignalLeftIntensity, 1);
  signal.update(null);
  assert.equal(at(end + 3335).rearLightLeftIntensity, 1);
  assert.equal(signal.nextVisualChange(end + 3335), Infinity);
});

for (const side of ['left', 'right']) {
  test(`${side} is dark between flashes during brake transitions and restores red on cancel`, () => {
    const signal = new ManeuverSignalLighting();
    const active = side === 'left' ? 'Left' : 'Right';
    const opposite = side === 'left' ? 'Right' : 'Left';
    signal.update(['turn', side]);
    for (const [ms, amber, brake] of [[0, 1, 0], [334, 0, .6], [667, 1, 1], [1000, 0, 1]]) {
      const state = signal.apply(ms, { ...defaultVisualState, brakeIntensity: brake }, false);
      assert.equal(state[`turnSignal${active}Intensity`], amber);
      assert.equal(state[`rearLight${active}Intensity`], 0);
      assert.equal(state[`rearLight${opposite}Intensity`], 1);
      assert.equal(state.brakeIntensity, brake);
    }
    const braking = { ...defaultVisualState, brakeIntensity: 1 };
    signal.update(null);
    assert.equal(signal.apply(1001, braking, false), braking);
  });
}

test('a continuous signal flashes 90 times per minute', () => {
  const signal = new ManeuverSignalLighting();
  signal.update(['turn', 'left']);
  let previousAmber = 0;
  let flashes = 0;
  for (let ms = 0; ms < 60000; ms++) {
    const amber = signal.apply(ms, defaultVisualState, false).turnSignalLeftIntensity;
    if (amber && !previousAmber) flashes++;
    previousAmber = amber;
  }
  assert.equal(flashes, 90);
});

test('OSRM uses connected legal exits from intermediate intersections', async () => {
  const window = {};
  const coordinates = [[0, 0], [0, .001], [0, .002], [.001, .002]];
  const intersection = (i, out, entry) => ({
    location: coordinates[i], bearings: [0, 90, 180, 270], in: 2, out, entry,
  });
  const steps = [
    { maneuver: { type: 'depart', location: coordinates[0] },
      geometry: { coordinates: coordinates.slice(0, 3) },
      intersections: [
        { location: coordinates[0], bearings: [0], out: 0, entry: [true] },
        intersection(1, 0, [true, true, false, false]),
      ] },
    { maneuver: { type: 'turn', modifier: 'right', location: coordinates[2] },
      geometry: { coordinates: coordinates.slice(2) },
      intersections: [intersection(2, 1, [true, true, false, false])] },
    { maneuver: { type: 'arrive', location: coordinates[3] },
      geometry: { coordinates: [coordinates[3], coordinates[3]] },
      intersections: [{ location: coordinates[3] }] },
  ];
  vm.runInNewContext(
    fs.readFileSync(path.join(__dirname, '../../web/yandex_maps.js'), 'utf8'),
    {
      window, AbortController, clearTimeout, setTimeout,
      document: { querySelector: () => null },
      fetch: async () => ({ ok: true, json: async () => ({
        code: 'Ok',
        routes: [{ geometry: { type: 'LineString', coordinates }, legs: [{ steps }] }],
      }) }),
    },
  );
  const route = () => window.parkTrackYandexMaps.route(0, 0, .002, .001).then(JSON.parse);
  assert.deepEqual((await route()).maneuverPositions, [2]);
  assert.deepEqual((await route()).signalTopology, [
    [1, false, true, null, null],
    [2, false, false, 'turn right', 'right'],
  ]);
  steps[0].intersections[1].entry = [true, false, false, true];
  assert.deepEqual((await route()).signalTopology[0], [1, true, false, null, null]);
  steps[1].maneuver = {
    ...steps[1].maneuver, modifier: 'uturn', bearing_before: 0, bearing_after: 198,
  };
  assert.deepEqual((await route()).signalTopology[1], [2, false, false, 'turn uturn', 'left']);
  steps[1].maneuver.bearing_after = 162;
  assert.equal((await route()).signalTopology[1][4], 'right');
  steps[1].maneuver.bearing_after = 180;
  assert.equal((await route()).signalTopology[1][4], null);
  steps[1].maneuver.modifier = 'right';
  steps[1].intersections[0] = {
    location: coordinates[2], bearings: [90, 180], in: 1, out: 0, entry: [true, false],
  };
  assert.deepEqual((await route()).signalTopology[1], [2, false, false, null, null]);
  delete steps[0].intersections[1].entry;
  assert.deepEqual((await route()).signalTopology, []);
});
