const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const test = require('node:test');
const vm = require('node:vm');

const source = fs.readFileSync(path.join(__dirname, '../../web/yandex_maps.js'), 'utf8');
const api = {
  YMapFeature: class {
    constructor(props) { this.props = props; }
    update(props) { Object.assign(this.props, props); }
  },
};
api.YMapMarker = api.YMapFeature;
const loadBridge = (globals = {}) => {
  const window = {
    parkTrackNavigationMarker: {
      createOverlay: () => ({ setPosition() {}, setHeading() {}, destroy() {} }),
    },
  };
  vm.runInNewContext(source.replace(
    '  window.parkTrackYandexMaps = {',
    '  renderingApi = api; window.render = render; window.renderPositions = renderPositions; window.parkTrackYandexMaps = {',
  ), { api, window, document: { querySelector: () => null }, ...globals });
  return window;
};
const window = loadBridge();

const routeStyle = {
  routeWidth: 14,
  routeOutlineWidth: 1,
  gradientLength: 5,
  arrowOutlineWidth: 1.4,
  arrowFill: '#ffffff',
};
const createEntry = () => {
  const objects = new Set();
  return {
    map: {
      zoom: 18,
      addChild: (object) => objects.add(object),
      removeChild: (object) => objects.delete(object),
    },
    objects,
    navigationFeatures: new Map(),
    routeObjects: [],
    zoneFeatures: new Map(),
    zoneGeometryObjects: [],
    zoneMarkerObjects: [],
    positionObjects: [],
  };
};
const lines = [
  ['#13c65b', '#128345', [[0, 0], [0.001, 0]]],
  ['#f03b44', '#9a242b', [[0.001, 0], [0.002, 0]]],
];

test('clustered parking geometry can be selected during route selection', () => {
  const entry = createEntry();
  const bridge = loadBridge({
    document: { createElement: () => ({ style: {} }) },
    performance: { now: () => 1 },
  });
  const zone = id => ({
    id, center: [61, 34], points: [[61, 34], [61.001, 34], [61, 34.001]],
    freeCount: 6, isActive: true,
  });
  const zones = [zone(1), zone(2)];
  const taps = [];
  entry.onZoneTap = id => taps.push(id);
  bridge.render(entry, { zones });
  assert.equal(entry.zoneFeatures.get(2).props.onClick, undefined);
  bridge.render(entry, { zones, previewLines: lines });
  entry.zoneFeatures.get(2).props.onClick();
  assert.deepEqual(taps, [2]);
  bridge.render(entry, { zones });
  assert.equal(entry.zoneFeatures.get(2).props.onClick, undefined);
});

test('shared geometry stays beneath the selected line and unrelated features are reused', () => {
  const entry = createEntry();
  const alternative = [42, [[0, 0], [0.001, 0], [0.002, 0.001]]];
  const untouched = [43, [[0, 0], [0.001, 0], [0.002, -0.001]]];
  const state = {
    navigationMapStyle: routeStyle, previewLines: lines,
    alternatives: [alternative, untouched], alternativeColor: '#818b90', theme: 'light',
  };
  window.render(entry, state);
  const selected = entry.routeObjects[0];
  const gray = entry.alternativeFeatures.get(42).object;
  const retained = entry.alternativeFeatures.get(43).object;
  assert(gray.props.style.zIndex < selected.props.style.zIndex);
  assert.equal(gray.props.style.stroke[0].color, '#ffffff');
  assert.equal(gray.props.style.stroke[1].color, '#818b90');
  assert(gray.props.style.stroke[0].width > gray.props.style.stroke[1].width);
  window.render(entry, { ...state, alternatives: [untouched], previewLines: lines.slice(0, 1) });
  assert(!entry.objects.has(gray));
  assert.equal(entry.routeObjects[0], selected);
  assert.equal(entry.alternativeFeatures.get(43).object, retained);
});

test('renders one joined route with matching five-pixel traffic transitions', () => {
  const entry = createEntry();
  const state = { navigationMapStyle: routeStyle, navigationLines: lines };
  window.render(entry, state);
  assert.equal(entry.objects.size, 1);
  const route = [...entry.objects][0];
  const verifyGradient = () => {
    const { geometry, style } = route.props;
    const [body, outline] = style.stroke;
    assert.equal(geometry.type, 'LineString');
    assert.equal(body.width, 12);
    assert.equal(outline.width, 14);
    for (const { palette } of style.stroke) {
      assert(palette.length > 2);
      assert.equal(palette.reduce((sum, { count }) => sum + count, 0), geometry.coordinates.length - 1);
    }
    assert.equal(body.palette.at(0).color, lines[0][0]);
    assert.equal(body.palette.at(-1).color, lines[1][0]);
    assert.equal(outline.palette.at(0).color, lines[0][1]);
    assert.equal(outline.palette.at(-1).color, lines[1][1]);
    const firstCut = geometry.coordinates[body.palette[0].count][0];
    const lastCut = geometry.coordinates.at(-1 - body.palette.at(-1).count)[0];
    const transitionPixels = (lastCut - firstCut) * (256 * 2 ** entry.map.zoom) / 360;
    assert(Math.abs(transitionPixels - 5) < 0.001);
  };
  verifyGradient();
  entry.map.zoom = 19;
  window.render(entry, state);
  assert.equal([...entry.objects][0], route);
  verifyGradient();
});

test('renders one closed white polygon per maneuver and keeps presentation keys stable', () => {
  const entry = createEntry();
  const ring = [[0, 0], [1, 0], [0, 1], [0, 0]];
  const arrows = [
    { id: 8, primary: true, outline: ring, outlineColor: '#128345' },
    { id: 12, primary: false, outline: ring, outlineColor: '#9a242b' },
  ];
  window.render(entry, {
    navigationMapStyle: routeStyle,
    navigationManeuvers: arrows,
  });
  assert.equal(entry.objects.size, 2);
  const [primary, secondary] = [...entry.objects];
  assert.equal(primary.props.geometry.type, 'Polygon');
  assert.equal(secondary.props.geometry.type, 'Polygon');
  assert(primary.props.style.zIndex > secondary.props.style.zIndex);
  assert.equal(secondary.props.style.fill, '#ffffff');
  assert.equal(secondary.props.style.stroke[0].color, '#9a242b');
  assert.equal(secondary.props.style.stroke[0].width, 1.4);
  window.render(entry, {
    navigationMapStyle: routeStyle,
    navigationManeuvers: [{ ...arrows[1], primary: true }],
  });
  assert.equal(entry.objects.size, 1);
  assert.equal([...entry.objects][0], secondary);
});

test('draws selected preview traffic and retains a solid fallback route', () => {
  const entry = createEntry();
  const state = {
    navigationMapStyle: routeStyle,
    route: [[0, 0], [0, 0.002]],
    previewLines: lines,
    previewFallbackColor: '#648ff3',
    previewFallbackOutline: '#3b60a4',
  };
  window.render(entry, state);
  assert.equal(entry.objects.size, 1);
  assert([...entry.objects][0].props.style.stroke[0].palette.length > 2);
  window.render(entry, { ...state, previewLines: [] });
  assert.equal(entry.objects.size, 1);
  assert.equal([...entry.objects][0].props.style.stroke[0].color, '#648ff3');
  assert.equal([...entry.objects][0].props.style.stroke[1].color, '#3b60a4');
});

test('carries the displayed marker position across both navigation handoffs', () => {
  const entry = createEntry();
  const frames = new Map();
  let time = 0;
  let next = 0;
  const bridge = loadBridge({
    document: {
      getElementById: () => ({}),
      createElement: () => ({ style: { setProperty() {} }, setAttribute() {} }),
    },
    performance: { now: () => time },
    requestAnimationFrame: (frame) => {
      frames.set(++next, frame);
      return next;
    },
    cancelAnimationFrame: (id) => frames.delete(id),
  });
  const tick = (timestamp) => {
    time = timestamp;
    const pending = [...frames.values()];
    frames.clear();
    for (const frame of pending) frame(timestamp);
  };
  bridge.renderPositions(entry, { user: [0, 0] });
  const browsingMarker = entry.userMarkerObject;
  bridge.renderPositions(entry, { navigation: [0, 0.001] });
  assert.equal(entry.userMarkerElement.style.display, 'none');
  assert.equal(entry.navigationCoordinates[0], 0);
  tick(280);
  assert.equal(entry.navigationCoordinates[0], 0.001);
  bridge.renderPositions(entry, { user: [0, 0] });
  assert.equal(entry.userMarkerObject, browsingMarker);
  assert.equal(entry.userMarkerElement.style.display, '');
  assert.equal(entry.userMarkerCoordinates[0], 0.001);
  tick(1230);
  assert.equal(entry.userMarkerCoordinates[0], 0);
});

test('keeps the navigation marker alive through landing and resumes the browsing marker at touchdown', () => {
  const entry = createEntry();
  const bridge = loadBridge({
    document: {
      getElementById: () => ({}),
      createElement: () => ({ style: { setProperty() {} }, setAttribute() {} }),
    },
    performance: { now: () => 0 },
    requestAnimationFrame: () => 1,
    cancelAnimationFrame() {},
  });
  let landingDone;
  let destroys = 0;
  bridge.parkTrackNavigationMarker.createOverlay = () => ({
    setPosition() {},
    setHeading() {},
    beginLanding(done) {
      landingDone = done;
      return true;
    },
    destroy() { destroys++; },
  });
  bridge.renderPositions(entry, { user: [0, 0] });
  bridge.renderPositions(entry, { navigation: [0, 0.001] });
  entry.latestState = { user: [0, 0.002] };
  bridge.renderPositions(entry, entry.latestState);
  assert.equal(destroys, 0);
  assert.equal(entry.userMarkerElement.style.display, 'none');

  landingDone();
  assert.equal(destroys, 1);
  assert.equal(entry.userMarkerElement.style.display, '');
  assert.equal(entry.userMarkerCoordinates[0], 0);
});

test('OSRM exposes route-vertex decisions only where a legal alternative exists', async () => {
  const coordinates = Array.from({ length: 7 }, (_, index) => [index, 0]);
  const step = (index, type, entry, out = 1, modifier = 'left') => ({
    geometry: { coordinates: coordinates.slice(index, index + 2) },
    maneuver: { type, location: coordinates[index], modifier },
    intersections: [{ entry, in: 0, out }],
  });
  const steps = [
    step(0, 'depart', [false, true, true]),
    step(1, 'turn', [true, true, false]),
    step(2, 'notification', [false, true, true]),
    step(3, 'fork', [false, true, true]),
    step(4, 'turn', [true, true, false], 0, 'uturn'),
    step(5, 'continue', []),
    step(6, 'arrive', [false, true, true]),
  ];
  const bridge = loadBridge({
    AbortController,
    setTimeout,
    clearTimeout,
    document: { querySelector: () => null },
    fetch: async () => ({
      ok: true,
      json: async () => ({
        code: 'Ok',
        routes: [{ geometry: { type: 'LineString', coordinates }, legs: [{ steps }] }],
      }),
    }),
  });
  const response = JSON.parse(await bridge.parkTrackYandexMaps.route(0, 0, 0, 6));
  assert.deepEqual(response.maneuverPositions, [3, 4]);
});

test('keeps the OSRM road departure and rejects unsuccessful or invalid payloads', async () => {
  const geometry = { type: 'LineString', coordinates: [[34.393795, 61.792632], [34.373229, 61.790921]] };
  const waypoints = [{ location: geometry.coordinates[0], distance: 445.29 }];
  const request = async (payload, status = 200) => {
    const bridge = loadBridge({
      AbortController, setTimeout, clearTimeout,
      console: { debug() {}, error() {} },
      fetch: async url => {
        assert.match(url, /34\.387,61\.795;34\.37285,61\.7912\?/);
        return { ok: status === 200, status, json: async () => payload };
      },
    });
    return JSON.parse(await bridge.parkTrackYandexMaps.route(61.795, 34.387, 61.7912, 34.37285));
  };
  const route = await request({ code: 'Ok', routes: [{ geometry, legs: [null] }], waypoints });
  assert.deepEqual(route.roadStart, [61.792632, 34.393795]);
  assert.deepEqual(route.points, [[61.792632, 34.393795], [61.790921, 34.373229]]);
  assert.deepEqual(route.maneuverPositions, []);
  assert.equal(await request({ code: 'NoRoute' }).then(r => r.error), 'osrm_http_200_NoRoute');
  assert.equal(await request({ code: 'NoSegment' }, 400).then(r => r.error), 'osrm_http_400_NoSegment');
  assert.equal(await request({ code: 'Ok', routes: [] }).then(r => r.error), 'osrm_invalid_geometry');
  assert.equal(await request({ code: 'Ok', routes: [{
    geometry: { ...geometry, coordinates: [...geometry.coordinates, [null, 61.7]] },
  }] }).then(r => r.error), 'osrm_invalid_geometry');
});

test('asks OSRM for real alternatives in one request and drops invalid geometry', async () => {
  const first = [[34, 61], [34.5, 61]];
  const second = [[34, 61], [34.25, 61.2], [34.5, 61]];
  let requests = 0;
  const bridge = loadBridge({
    AbortController, setTimeout, clearTimeout,
    fetch: async url => {
      requests++;
      assert.match(url, /[?&]alternatives=3/);
      return { ok: true, json: async () => ({
        code: 'Ok',
        routes: [
          { geometry: { type: 'LineString', coordinates: first }, duration: 300, distance: 27000 },
          { geometry: null },
          {
            geometry: { type: 'LineString', coordinates: second }, duration: 420, distance: 45000,
            legs: [{ steps: [{ intersections: [{ classes: ['toll'] }] }] }],
          },
        ],
      }) };
    },
  });
  const result = JSON.parse(await bridge.parkTrackYandexMaps.route(61, 34, 61, 34.5, null, true));
  assert.equal(requests, 1);
  assert.deepEqual(result.routes.map(route => route.duration), [300, 420]);
  assert.deepEqual(result.routes.map(route => route.hasTolls), [false, true]);
  assert.deepEqual(result.routes[1].points, [[61, 34], [61.2, 34.25], [61, 34.5]]);
});

test('forwards a trusted departure heading to the OSRM fallback', async () => {
  let requested;
  const bridge = loadBridge({
    AbortController, setTimeout, clearTimeout,
    fetch: async url => {
      requested = String(url);
      return {
        ok: true,
        json: async () => ({
          code: 'Ok',
          routes: [{
            geometry: { type: 'LineString', coordinates: [[34, 61], [34.01, 61.01]] },
            legs: [],
          }],
        }),
      };
    },
  });
  await bridge.parkTrackYandexMaps.route(61, 34, 61.01, 34.01, null, false, 270);
  assert.match(requested, /[?&]bearings=270,45;/);
});
