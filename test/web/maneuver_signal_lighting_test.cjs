'use strict';

const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const test = require('node:test');
const vm = require('node:vm');
require('../../web/navigation_marker_geometry.js');
const { NavigationMarkerStartup, defaultVisualState } = globalThis.parkTrackMarkerGeometry;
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
  assert.equal(at(3031).turnSignalLeftIntensity, 0);
  assert.equal(at(3032).turnSignalLeftIntensity, 1);
  assert.equal(at(3032).rearLightLeftIntensity, 0);
  assert.equal(at(3032).rearLightRightIntensity, 1);
  assert.equal(signal.nextVisualChange(3032), 3365);
  assert.equal(signal.update(3300, ['switchback', 'left'], 2), false);
  assert.equal(at(3364).turnSignalLeftIntensity, 1);
  assert.equal(at(3365).turnSignalLeftIntensity, 0);
  assert.equal(at(3365).rearLightLeftIntensity, 1);
  assert.equal(at(3698).turnSignalLeftIntensity, 1);
  assert.equal(at(5800).turnSignalLeftIntensity, 0);
  assert.equal(signal.nextVisualChange(5800), Infinity);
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
