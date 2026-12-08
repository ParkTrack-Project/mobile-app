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
  signal.update(2500, ['switchback', 'left'], 1);
  const at = (ms) => {
    const base = startup.apply(ms, defaultVisualState);
    return signal.apply(ms, base, base !== defaultVisualState);
  };
  const end = startupTiming.end;
  assert.equal(at(end - 1).turnSignalLeftIntensity, 0);
  assert.equal(at(end).turnSignalLeftIntensity, 1);
  assert.equal(at(end).rearLightLeftIntensity, 0);
  assert.equal(at(end).rearLightRightIntensity, 1);
  assert.equal(signal.nextVisualChange(end), end + 333);
  assert.equal(signal.update(end + 268, ['switchback', 'left'], 2), false);
  assert.equal(at(end + 332).turnSignalLeftIntensity, 1);
  assert.equal(at(end + 333).turnSignalLeftIntensity, 0);
  assert.equal(at(end + 333).rearLightLeftIntensity, 0);
  assert.equal(at(end + 666).turnSignalLeftIntensity, 1);
  assert.equal(at(end + 2800).turnSignalLeftIntensity, 0);
  assert.equal(signal.nextVisualChange(end + 2800), Infinity);
});

test('right indicator suppresses braking red in both phases and restores it on cancel', () => {
  const signal = new ManeuverSignalLighting();
  const braking = { ...defaultVisualState, rearLightLeftIntensity: 1.8, rearLightRightIntensity: 1.8 };
  signal.update(0, ['turn', 'right'], 1);
  for (const [time, amber] of [[0, 1], [333, 0], [666, 1]]) {
    const state = signal.apply(time, braking, false);
    assert.equal(state.rearLightLeftIntensity, 1.8);
    assert.equal(state.rearLightRightIntensity, 0);
    assert.equal(state.turnSignalRightIntensity, amber);
  }
  signal.update(700, null, 2);
  assert.equal(signal.apply(700, braking, false), braking);
});

test('OSRM reports an intermediate legal right turn absent from the instructions', async () => {
  const window = {};
  const coordinates = [[0, 0], [0, .001], [0, .002], [.001, .002]];
  const intersection = (i, out, entry) => ({
    location: coordinates[i], bearings: [0, 90, 180], in: 2, out, entry,
  });
  const steps = [
    { maneuver: { type: 'depart', location: coordinates[0] },
      geometry: { coordinates: coordinates.slice(0, 3) },
      intersections: [{ location: coordinates[0] }, intersection(1, 0, [true, true, false])] },
    { maneuver: { type: 'turn', modifier: 'right', location: coordinates[2] },
      geometry: { coordinates: coordinates.slice(2) },
      intersections: [intersection(2, 1, [true, true, false])] },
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
  assert.deepEqual((await route()).signalTopology, [
    [1, false, true, null, 0], [2, false, false, 'right', 4],
  ]);
  delete steps[0].intersections[1].entry;
  assert.deepEqual((await route()).signalTopology, []);
});
