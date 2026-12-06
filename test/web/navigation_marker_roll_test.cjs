'use strict';

const assert = require('node:assert/strict');
const test = require('node:test');
require('../../web/navigation_marker_geometry.js');
const { NavigationMarkerRoll } = require('../../web/navigation_marker.js');

test('roll interpolates continuously and the same target cannot restart it', () => {
  const roll = new NavigationMarkerRoll();
  const limit = Math.PI / 30;
  roll.retarget(-1, 0);
  assert.equal(roll.angle(0), 0);
  assert.equal(roll.angle(120), -limit / 2);
  assert.equal(roll.running(240), false);
  assert.equal(roll.angle(240), -limit);
  roll.retarget(0, 240);
  roll.retarget(0, 360);
  assert.equal(roll.angle(360), -limit / 2);
  assert.equal(roll.angle(480), 0);
});
