'use strict';

const assert = require('node:assert/strict');
const test = require('node:test');
require('../../web/navigation_marker_geometry.js');
const {
  defaultVisualState,
  NavigationMarkerFlight,
  NavigationMarkerStartup,
  startupTiming,
} = globalThis.parkTrackMarkerGeometry;

test('takeoff starts with the front-light boundary and does not restart', () => {
  const startup = new NavigationMarkerStartup();
  const flight = new NavigationMarkerFlight();
  const frame = (now) => flight.apply(
    now, startup.takeoffElapsed(now), startup.apply(now, defaultVisualState));
  assert.equal(frame(100).hoverHeight, 0);
  startup.firstVisibleFrame(1000);
  const frontLightOn = 1000 + startupTiming.end;
  assert.equal(frame(frontLightOn - 1).frontLightIntensity, 0);
  assert.equal(frame(frontLightOn).frontLightIntensity, 1);
  assert.equal(frame(frontLightOn).hoverHeight, 0);
  assert.equal(frame(frontLightOn).bodyScale, .91);
  assert.equal(frame(frontLightOn).shadowRadius, defaultVisualState.shadowRadius * .76);
  assert.equal(frame(frontLightOn + 325).hoverHeight, defaultVisualState.hoverHeight / 2);
  assert.ok(Math.abs(frame(frontLightOn + 325).bodyScale - .955) < 1e-10);
  assert.equal(frame(frontLightOn + 650).hoverHeight, defaultVisualState.hoverHeight);
  assert.equal(frame(frontLightOn + 650).bodyScale, 1);
  assert.equal(frame(10_000), defaultVisualState);
});

test('landing interrupts takeoff smoothly and shuts down lights in order', () => {
  const flight = new NavigationMarkerFlight();
  assert.equal(flight.land(1000, -1), false);
  assert.equal(flight.land(1000, 325), true);
  assert.equal(flight.land(1050, 500), false);
  const frame = (now) => flight.apply(now, 2000, defaultVisualState);
  assert.equal(frame(1000).hoverHeight, defaultVisualState.hoverHeight / 2);
  assert.equal(frame(1300).hoverHeight, defaultVisualState.hoverHeight / 4);
  assert.equal(frame(1000).turnSignalLeftIntensity, 0);
  assert.equal(frame(1599).frontLightIntensity, 1);
  assert.equal(frame(1600).frontLightIntensity, 0);
  assert.equal(frame(1600).internalLightIntensity, 0);
  assert.equal(frame(1600).bodyScale, .91);
  assert.equal(frame(1700).rearLightLeftIntensity, .5);
  assert.equal(frame(1800).rearLightRightIntensity, 0);
  assert.equal(flight.finished(1799), false);
  assert.equal(flight.finished(1800), true);
  assert.ok(frame(1300).shadowRadius < defaultVisualState.shadowRadius);
  assert.ok(frame(1300).shadowSoftness < defaultVisualState.shadowSoftness);
  assert.ok(frame(1300).shadowOpacity > defaultVisualState.shadowOpacity);
  flight.cancel();
  assert.equal(flight.finished(2000), false);
});

test('unlit flight uses elevation immediately and releases the marker at touchdown', () => {
  const flight = new NavigationMarkerFlight();
  const unlit = {
    ...defaultVisualState, frontLightIntensity: 0, internalLightIntensity: 0,
    rearLightLeftIntensity: 0, rearLightRightIntensity: 0,
  };
  const airborne = flight.apply(325, 325, unlit);
  assert.equal(airborne.hoverHeight, unlit.hoverHeight / 2);
  assert.equal(airborne.frontLightIntensity, 0);
  assert.equal(airborne.rearLightLeftIntensity, 0);
  assert(flight.land(1000, 325, false));
  assert.equal(flight.finished(1599), false);
  assert.equal(flight.finished(1600), true);
  assert.equal(flight.apply(1600, 925, unlit).hoverHeight, 0);
});
