'use strict';

const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const test = require('node:test');
const vm = require('node:vm');

test('OSRM forwards ordered lanes at the maneuver rather than a later junction', async () => {
  const window = {};
  const coordinates = [[0, 0], [0, .01], [.01, .01], [.01, .02]];
  const lanes = [
    { indications: ['left'], valid: false },
    { indications: ['straight', 'right'], valid: true, active: false },
    { indications: ['right'], valid: true, active: true },
  ];
  const step = (first, last, type, intersections) => ({
    maneuver: { type, location: coordinates[first] },
    geometry: { coordinates: coordinates.slice(first, last + 1) },
    intersections,
  });
  vm.runInNewContext(
    fs.readFileSync(path.join(__dirname, '../../web/yandex_maps.js'), 'utf8'),
    {
      window, AbortController, clearTimeout, setTimeout,
      document: { querySelector: () => null },
      fetch: async () => ({ ok: true, json: async () => ({
        code: 'Ok',
        routes: [{
          geometry: { type: 'LineString', coordinates },
          legs: [{ steps: [
            step(0, 1, 'depart', []),
            step(1, 3, 'turn', [
              { location: coordinates[1], lanes },
              { location: coordinates[2], lanes: [{ indications: ['left'], valid: true }] },
            ]),
            step(3, 3, 'arrive', []),
          ] }],
        }],
      }) }),
    },
  );

  const route = JSON.parse(await window.parkTrackYandexMaps.route(0, 0, .02, .01));
  assert.deepEqual(route.routeLaneSigns, [
    [1, 1, [[['left'], false, false], [['straight', 'right'], true, false], [['right'], true, true]]],
  ]);
});
