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
  const window = {};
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
  const objects = new Set();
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

test('fades only the arrow and preserves route and polygon geometry', () => {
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
  assert.equal(arrow.props.style.fill, '#ffffff80');
  assert.equal(arrow.props.style.stroke[0].color, '#0e408c80');
  assert.equal(arrow.lastUpdate.geometry, undefined);
  assert.equal(arrow.props.geometry, ring);
  assert.equal(route.lastUpdate, undefined);

  renderNavigationRoute(entry, { ...state, navigationManeuvers: [] });
  assert.deepEqual([...entry.navigationFeatures.keys()], ['route']);
});

test('rotates the sized navigation marker and removes it when navigation ends', () => {
  const { entry, objects, renderPositions } = harness();
  entry.map.azimuth = Math.PI / 2;
  const state = {
    navigation: [0, 0, 90, true],
    navigationMarker: ['data:image/png;base64,arrow', 96, 114],
  };
  renderPositions(entry, state);
  const marker = entry.navigationMarkerElement;
  assert.equal(marker.child.src, state.navigationMarker[0]);
  assert.match(marker.style.cssText, /width:96px;height:114px/);
  assert.equal(marker.style.transform, 'rotate(0deg)');
  assert.equal(marker.style['--navigation-heading'], '0deg');

  renderPositions(entry, { ...state, navigation: [0, 0, 90, false] });
  assert.equal(marker.style.transform, 'rotate(-90deg)');
  assert.equal(marker.style['--navigation-heading'], '90deg');
  assert.equal(marker.style['--navigation-heading-transition'], 'none');

  renderPositions(entry, { ...state, navigation: [0, 0, 100, false] });
  assert.equal(marker.style['--navigation-heading'], '100deg');
  assert.equal(marker.style['--navigation-heading-transition'], 'transform 150ms ease-out');
  assert(entry.navigationMarkerObject.props.zIndex > 35);

  renderPositions(entry, { ...state, navigation: null });
  assert.equal(objects.size, 0);
});
