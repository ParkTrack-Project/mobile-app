'use strict';

const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const test = require('node:test');
const vm = require('node:vm');

test('OSRM forwards names on the outgoing step and omits unnamed turns', async () => {
  const window = {};
  const coordinates = [[0, 0], [0, .01], [.01, .01], [.01, .02], [.02, .02]];
  const step = (index, type, name) => ({
    name,
    maneuver: { type, location: coordinates[index] },
    geometry: { coordinates: coordinates.slice(index, index + 2) },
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
            step(0, 'depart', 'Incoming Street'),
            step(1, 'off ramp', 'Exit Road'),
            step(2, 'turn', ''),
            step(3, 'exit roundabout', 'Market Street'),
            step(4, 'arrive', 'Not an instruction'),
          ] }],
        }],
      }) }),
    },
  );

  const route = JSON.parse(await window.parkTrackYandexMaps.route(0, 0, .02, .02));
  assert.deepEqual(route.outgoingStreetNames, [
    [1, 'Exit Road'],
    [3, 'Market Street'],
  ]);
});

test('OSRM preserves the snapped departure and checks the status inside HTTP 200', async () => {
  const window = {};
  let payload = {
    code: 'Ok',
    routes: [{ geometry: { type: 'LineString', coordinates: [[34.39, 61.79], [34.38, 61.78]] } }],
    waypoints: [{ location: [34.39, 61.79], distance: 445 }],
  };
  vm.runInNewContext(
    fs.readFileSync(path.join(__dirname, '../../web/yandex_maps.js'), 'utf8'),
    {
      window, AbortController, clearTimeout, setTimeout,
      document: { querySelector: () => null },
      fetch: async () => ({ ok: true, status: 200, json: async () => payload }),
    },
  );
  const route = () => window.parkTrackYandexMaps.route(61.795, 34.387, 61.78, 34.38).then(JSON.parse);
  assert.deepEqual((await route()).roadStart, [61.79, 34.39]);
  payload = { code: 'NoRoute' };
  assert.deepEqual(await route(), { error: 'osrm_http_200_NoRoute' });
});
