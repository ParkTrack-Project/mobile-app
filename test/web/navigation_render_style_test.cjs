const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const test = require('node:test');
const vm = require('node:vm');

const source = fs.readFileSync(path.join(__dirname, '../../web/yandex_maps.js'), 'utf8');

function harness() {
  class MapObject {
    constructor(props, element) {
      this.props = props;
      this.element = element;
    }

    update(props) {
      this.lastUpdate = props;
      this.props = { ...this.props, ...props };
    }
  }
  const objects = new Set();
  const window = {
    parkTrackNavigationMarker: {
      createOverlay() {
        const model = {
          setPosition(coordinates) { this.coordinates = coordinates; },
          setHeading(heading) { this.heading = heading; },
          destroy() { objects.delete(this); },
        };
        objects.add(model);
        return model;
      },
    },
  };
  const api = { YMapFeature: MapObject, YMapMarker: MapObject };
  const document = {
    createElement() {
      return {
        style: { setProperty(name, value) { this[name] = value; } },
        replaceChildren(child) { this.child = child; },
      };
    },
  };
  vm.runInNewContext(source.replace(
    '  window.parkTrackYandexMaps = {',
    '  renderingApi = api; window.draw = { renderNavigationRoute, renderPositions }; window.parkTrackYandexMaps = {',
  ), { api, document, window });
  const entry = {
    map: {
      azimuth: 0,
      zoom: 17,
      addChild: (object) => objects.add(object),
      removeChild: (object) => objects.delete(object),
    },
    navigationFeatures: new Map(),
    positionObjects: [],
  };
  return { ...window.draw, entry, objects };
}

test('keeps maneuver fill and outline opaque over the route', () => {
  const { entry, renderNavigationRoute } = harness();
  const state = {
    navigationMapStyle: {
      routeWidth: 14, routeOutlineWidth: 1, gradientLength: 5,
      arrowFill: '#ffffff', arrowOutlineWidth: 1.4,
    },
    navigationLines: [['#1975ff', '#0e408c', [[0, 0], [1, 0]]]],
    navigationManeuvers: [{
      id: 1,
      primary: true,
      outline: [[0, 0], [0, 1], [1, 0], [0, 0]],
      fillColor: '#ffffff',
      outlineColor: '#0e408c',
    }],
  };
  renderNavigationRoute(entry, state);
  const route = entry.navigationFeatures.get('route').object;
  const arrow = entry.navigationFeatures.get('maneuver-1').object;
  const ring = arrow.props.geometry;

  state.navigationManeuvers[0] = {
    ...state.navigationManeuvers[0],
    fillColor: '#ffffff80',
    outlineColor: '#0e408c80',
  };
  renderNavigationRoute(entry, state);
  assert.equal(arrow.props.style.fill, '#ffffff');
  assert.equal(arrow.props.style.fillOpacity, 1);
  assert.equal(arrow.props.style.stroke[0].opacity, 1);
  assert.equal(arrow.props.style.stroke[0].color, '#0e408c');
  assert.equal(arrow.lastUpdate.geometry, undefined);
  assert.equal(arrow.props.geometry, ring);
  assert.equal(route.lastUpdate, undefined);

  renderNavigationRoute(entry, { ...state, navigationManeuvers: [] });
  assert.deepEqual([...entry.navigationFeatures.keys()], ['route']);
});

test('updates one world-space marker in either camera mode and removes it on exit', () => {
  const { entry, objects, renderPositions } = harness();
  entry.map.azimuth = Math.PI / 2;
  const state = {
    navigation: [0, 0, 90, true],
  };
  renderPositions(entry, state);
  const marker = entry.navigationMarkerObject;
  assert.equal(marker.heading, 90);
  assert.deepEqual(Array.from(marker.coordinates), [0, 0]);

  renderPositions(entry, { ...state, navigation: [0, 0, 90, false] });
  assert.equal(marker.heading, 90);
  assert.equal(entry.navigationMarkerObject, marker);

  renderPositions(entry, { ...state, navigation: [0, 0, 100, false] });
  assert.equal(marker.heading, 100);
  assert.equal(objects.size, 1);

  renderPositions(entry, { ...state, navigation: null });
  assert.equal(objects.size, 0);
});
