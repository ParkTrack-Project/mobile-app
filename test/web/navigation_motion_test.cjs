'use strict';

const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const test = require('node:test');

function bridgeWithClock() {
  let time = 0;
  let nextFrame = 0;
  const callbacks = new Map();
  const context = {
    window: {},
    document: { hidden: false },
    performance: { now: () => time },
    requestAnimationFrame: (callback) => {
      callbacks.set(++nextFrame, callback);
      return nextFrame;
    },
    cancelAnimationFrame: (id) => callbacks.delete(id),
  };
  const js = fs.readFileSync(path.join(__dirname, '../../web/yandex_maps.js'), 'utf8');
  vm.runInNewContext(js.replace('  window.parkTrackYandexMaps = {', `
    globalThis.exported = { animateNavigationMarker, entries };
    window.parkTrackYandexMaps = {`), context);
  const entry = {
    map: {
      center: [30, 60], zoom: 10, azimuth: 0, tilt: 0,
      update(command) {
        if (!command.location) return;
        entry.camera = command;
        this.center = command.location.center;
        this.zoom = command.location.zoom;
        this.azimuth = command.camera.azimuth;
        this.tilt = command.camera.tilt;
      },
    },
    navigationCoordinates: [30, 60],
    navigationMarkerObject: { setPosition() {} },
  };
  context.exported.entries.set('map', entry);
  return {
    entry,
    motion: (target, state) => context.exported.animateNavigationMarker(entry, target, state),
    follow: (zoom = 17, bearing = 0, duration = 120) =>
      context.window.parkTrackYandexMaps.follow('map', 60, 30, zoom, bearing, 0, 0, 0, 0, duration),
    frame: (milliseconds) => {
      time = milliseconds;
      const pending = [...callbacks.values()];
      callbacks.clear();
      for (const callback of pending) callback(time);
    },
    pending: () => callbacks.size,
  };
}

test('one follow command samples the existing marker animation', () => {
  const { entry, motion, follow, frame } = bridgeWithClock();
  motion([30.0002, 60], { navigationFixId: 1, navigationCorrectionMs: 480 });
  frame(120);
  follow();
  assert.ok(Math.abs(entry.navigationCoordinates[0] - 30.00005) < 1e-8);
  assert.ok(Math.abs(entry.camera.location.center[0] - 30.0001) < 1e-8);
  frame(600);
  assert.deepEqual(entry.navigationCoordinates, [30.0002, 60]);
});

test('reroute cancels the forecast and a stationary fix holds its display position', () => {
  const { entry, motion, frame, pending } = bridgeWithClock();
  motion([30.0001, 60], { navigationFixId: 1, navigationCorrectionMs: 480 });
  assert.equal(pending(), 1);
  motion([30.002, 60], { navigationFixId: null, navigationCorrectionMs: 0 });
  assert.equal(pending(), 0);
  frame(600);
  assert.deepEqual(entry.navigationCoordinates, [30.002, 60]);
  motion([30.00202, 60], {
    navigationFixId: 2, navigationCorrectionMs: 240, navigationJitterMeters: 3,
  });
  assert.equal(pending(), 0);
  assert.deepEqual(entry.navigationCoordinates, [30.002, 60]);
});

test('navigation entry reaches the latest zoom within its original duration', () => {
  const { entry, follow, frame } = bridgeWithClock();
  entry.latestState = { navigationFollowing: true, navigation: [60, 30, 90, true] };
  entry.navigationTarget = [30, 60];
  entry.navigationMarkerObject.headingAt = () => 90;
  follow(17, 90, 800);
  frame(400);
  assert.ok(entry.map.zoom > 10 && entry.map.zoom < 17);
  follow(18, 90, 800);
  frame(800);
  assert.equal(entry.map.zoom, 18);
});

test('heading-up follows the displayed marker heading from the first frame and through turns', () => {
  const { entry, follow, frame } = bridgeWithClock();
  entry.latestState = { navigationFollowing: true, navigation: [60, 30, 90, true] };
  entry.navigationTarget = [30, 60];
  entry.navigationMarkerObject.headingAt = (now) => now < 900 ? 90 : now < 1050 ? 135 : 180;
  follow(17, 90, 800);
  frame(16);
  assert.equal(entry.map.azimuth, -Math.PI / 2);
  frame(800);
  frame(816);
  entry.latestState.navigation[2] = 180;
  follow(17, 180);
  frame(900);
  assert.equal(entry.map.azimuth, -3 * Math.PI / 4);
  frame(1050);
  assert.equal(entry.map.azimuth, -Math.PI);
  entry.latestState.navigation[3] = false;
  follow();
  frame(1066);
  assert.equal(entry.map.azimuth, 0);
});
