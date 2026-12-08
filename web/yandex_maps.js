(function () {
  const entries = new Map();
  const defaultCenter = [34.359757, 61.789114]; // [lon, lat] for v3
  const defaultZoom = 14;

  let renderingApi = null;
  let renderingLocale = null;
  let renderingPromise = null;
  let routerApiConfigured = false;
  let legacyApiPromise;
  let trafficModule;
  const searchConfigPromises = new Map();
  let searchJsonpSequence = 0;
  const yandexRouteTimeoutMs = 4000;
  const osrmRouteTimeoutMs = 30000;
  const promoSelectors = [
    '[class*="-gotoymaps"]',
    '[class*="-gototech"]',
  ];

  function normalizeLocale(locale) {
    return locale === 'en_RU' ? 'en_RU' : 'ru_RU';
  }

  function serviceApiKey() {
    const url = document.querySelector('#yandex-legacy-api')?.dataset.src;
    return url ? new URL(url).searchParams.get('apikey') : null;
  }

  function loadLegacyApi() {
    if (window.ymaps?.ready) return Promise.resolve(window.ymaps);
    if (legacyApiPromise) return legacyApiPromise;
    const url = document.querySelector('#yandex-legacy-api')?.dataset.src;
    if (!url) return Promise.reject(new Error('ymaps21_unconfigured'));
    const script = document.createElement('script');
    script.src = url;
    legacyApiPromise = withTimeout(new Promise((resolve, reject) => {
      script.onload = () => window.ymaps?.ready
        ? resolve(window.ymaps) : reject(new Error('ymaps21_unavailable'));
      script.onerror = () => reject(new Error('ymaps21_load_failed'));
      document.head.appendChild(script);
    }), yandexRouteTimeoutMs, 'ymaps21_load_timeout').catch(error => {
      script.remove();
      legacyApiPromise = null;
      throw error;
    });
    return legacyApiPromise;
  }

  function routerApiKey() {
    const meta = document.querySelector('meta[name="yandex-router-api-key"]');
    const value = meta && typeof meta.content === 'string'
      ? meta.content.trim()
      : '';
    return value || null;
  }

  function configureRouterApi(api) {
    if (routerApiConfigured) return true;
    const routerKey = routerApiKey();
    if (!routerKey) return false;
    api.getDefaultConfig().setApikeys({ router: routerKey });
    routerApiConfigured = true;
    return true;
  }

  function serviceSearchLocale(locale) {
    return locale === 'ru_RU' ? 'ru_RU' : 'en_US';
  }

  function withTimeout(promise, timeoutMs, errorCode, signal) {
    return new Promise((resolve, reject) => {
      const cleanup = () => {
        clearTimeout(timeout);
        signal?.removeEventListener('abort', abort);
      };
      const fail = error => {
        cleanup();
        reject(error);
      };
      const abort = () => fail(signal.reason);
      const timeout = setTimeout(() => fail(new Error(errorCode)), timeoutMs);
      if (signal?.aborted) abort();
      else signal?.addEventListener('abort', abort, { once: true });
      Promise.resolve(promise).then(value => {
        cleanup();
        resolve(value);
      }, fail);
    });
  }

  function lngLatPoint(coordinate) {
    if (!Array.isArray(coordinate)) return null;
    const [longitude, latitude] = coordinate;
    return Number.isFinite(longitude) && Math.abs(longitude) <= 180 &&
      Number.isFinite(latitude) && Math.abs(latitude) <= 90
      ? [latitude, longitude] : null;
  }

  function drivingLine(geometry, provider) {
    const points = geometry?.type === 'LineString' && Array.isArray(geometry.coordinates)
      ? geometry.coordinates.map(lngLatPoint) : [];
    if (points.length < 2 || points.includes(null) ||
        !points.some(([lat, lon]) => lat !== points[0][0] || lon !== points[0][1])) {
      throw new Error(`${provider}_invalid_geometry`);
    }
    return points;
  }

  function matchesDepartureHeading(route, heading) {
    if (!Number.isFinite(heading)) return true;
    const [lat, lon] = route.points[0];
    const next = route.points.find(([latitude, longitude]) => latitude !== lat || longitude !== lon);
    if (!next) return false;
    const radians = Math.PI / 180;
    const deltaLongitude = (next[1] - lon) * radians;
    const from = lat * radians, to = next[0] * radians;
    const bearing = Math.atan2(
      Math.sin(deltaLongitude) * Math.cos(to),
      Math.cos(from) * Math.sin(to) - Math.sin(from) * Math.cos(to) * Math.cos(deltaLongitude)
    ) / radians;
    return Math.abs(((bearing - heading) % 360 + 540) % 360 - 180) < 70;
  }

  async function routeViaYandexV21(from, to, signal) {
    const api = await withTimeout(loadLegacyApi(), yandexRouteTimeoutMs,
      'ymaps21_load_timeout', signal);
    const route = await withTimeout(
      new Promise((resolve, reject) => {
        api.ready(() => {
          if (signal?.aborted) { reject(signal.reason); return; }
          try {
            api.route([from, to], { avoidTrafficJams: true }).then(resolve, reject);
          } catch (error) {
            reject(error);
          }
        }, reject);
      }),
      yandexRouteTimeoutMs, 'ymaps21_route_timeout', signal
    );
    const coordinates = [];
    const maneuverPositions = [];
    route.getPaths().each(path => {
      for (const segment of path.getSegments()) {
        const segmentPoints = segment.getCoordinates();
        if (!Array.isArray(segmentPoints) || segmentPoints.length < 2) continue;
        if (coordinates.length) maneuverPositions.push(coordinates.length - 1);
        for (const [lat, lon] of segmentPoints) {
          const previous = coordinates.at(-1);
          if (previous?.[0] !== lon || previous?.[1] !== lat) coordinates.push([lon, lat]);
        }
      }
    });
    const points = drivingLine({ type: 'LineString', coordinates }, 'ymaps21');
    const trafficDuration = route.getJamsTime();
    return {
      points,
      roadStart: points[0],
      duration: Number(trafficDuration) > 0 ? Number(trafficDuration) : Number(route.getTime()) || 0,
      distance: Number(route.getLength()) || 0,
      maneuverPositions,
    };
  }

  async function routeViaOsrm(fLat, fLon, tLat, tLon, signal, multiple = false, heading = null) {
    const controller = new AbortController();
    const timeout = setTimeout(() => controller.abort(), osrmRouteTimeoutMs);
    const abort = () => controller.abort();
    try {
      signal?.throwIfAborted();
      signal?.addEventListener('abort', abort, { once: true });
      const coordinates =
        `${encodeURIComponent(fLon)},${encodeURIComponent(fLat)};` +
        `${encodeURIComponent(tLon)},${encodeURIComponent(tLat)}`;
      const bearing = Number.isFinite(heading)
        ? `&bearings=${Math.round(((heading % 360) + 360) % 360)},45;`
        : '';
      const response = await fetch(
        `https://router.project-osrm.org/route/v1/driving/${coordinates}` +
          '?overview=full&geometries=geojson&steps=true' + bearing +
          (multiple ? '&alternatives=3' : ''),
        { signal: controller.signal }
      );
      let payload;
      try {
        payload = await response.json();
      } catch (error) {
        throw new Error(`osrm_http_${response.status}_invalid_json`, { cause: error });
      }
      const route = Array.isArray(payload?.routes) ? payload.routes[0] : null;
      const departure = payload?.waypoints?.[0];
      const legs = Array.isArray(route?.legs) ? route.legs : [];
      console.debug('[ParkTrackRoute] OSRM response', {
        status: response.status, code: payload?.code,
        vertices: route?.geometry?.coordinates?.length,
        departureOffsetMeters: departure?.distance,
        arrivalOffsetMeters: payload?.waypoints?.[1]?.distance,
        steps: legs[0]?.steps?.length,
      });
      if (!response.ok || payload?.code !== 'Ok') {
        const code = typeof payload?.code === 'string' ? payload.code : 'missing_code';
        throw new Error(`osrm_http_${response.status}_${code}`);
      }
      const convert = (option) => {
        const points = drivingLine(option?.geometry, 'osrm');
        const optionLegs = Array.isArray(option?.legs) ? option.legs : [];
        return {
          points,
          roadStart: lngLatPoint(departure?.location),
          duration: Number(option.duration) || 0,
          distance: Number(option.distance) || 0,
          hasTolls: optionLegs.some(leg => leg?.steps?.some(step =>
            step?.intersections?.some(intersection => intersection?.classes?.includes('toll')))),
          firstUTurnIndex: osrmFirstUTurnIndex(optionLegs[0]?.steps, points),
          outgoingStreetNames: osrmOutgoingStreetNames(optionLegs, points),
          maneuverPositions: osrmManeuverPositions(optionLegs, points),
          signalTopology: osrmSignalTopology(optionLegs, points),
          routeLaneSigns: osrmRouteLaneSigns(optionLegs, points),
        };
      };
      if (!multiple) return convert(route);
      const routes = validRouteOptions(payload.routes, convert);
      if (!routes.length) return convert(route);
      return { routes };
    } finally {
      clearTimeout(timeout);
      signal?.removeEventListener('abort', abort);
    }
  }

  function validRouteOptions(responses, convert) {
    const routes = [];
    for (const response of Array.isArray(responses) ? responses : []) {
      try {
        routes.push(convert(response));
      } catch (_) {
        // A malformed alternative can be omitted while valid results remain.
      }
    }
    return routes;
  }

  function osrmFirstUTurnIndex(steps, points) {
    if (!Array.isArray(steps)) return null;
    // The departure step spans the route from the start to the first maneuver.
    const departure = steps?.[0];
    const maneuver = steps?.[1]?.maneuver;
    if (departure?.maneuver?.type !== 'depart' ||
        maneuver?.type === 'arrive' || maneuver?.modifier !== 'uturn') {
      return null;
    }
    const coordinates = departure.geometry?.coordinates;
    if (!Array.isArray(coordinates)) return null;
    const index = coordinates.length - 1;
    if (index <= 0 || index >= points.length - 1) return null;
    if (!Array.isArray(maneuver.location)) return null;
    const [lon, lat] = maneuver.location;
    return points[index][0] === lat && points[index][1] === lon ? index : null;
  }

  function osrmManeuverPositions(legs, points) {
    const actionableTypes = new Set([
      'turn', 'merge', 'ramp', 'on ramp', 'off ramp', 'fork', 'end of road',
      'continue', 'roundabout', 'rotary', 'roundabout turn', 'exit roundabout', 'exit rotary'
    ]);
    const positions = [];
    let index = 0;
    for (const leg of legs || []) {
      if (!Array.isArray(leg?.steps)) return positions;
      for (const step of leg.steps) {
        if (!step) return positions;
        const { maneuver, geometry } = step;
        const intersection = step.intersections?.[0];
        const choices = intersection?.entry;
        const incoming = intersection?.in;
        const outgoing = intersection?.out;
        if (
          index > 0 &&
          index < points.length - 1 &&
          index !== positions.at(-1) &&
          actionableTypes.has(maneuver?.type) &&
          Array.isArray(maneuver.location) &&
          maneuver.location[0] === points[index][1] &&
          maneuver.location[1] === points[index][0] &&
          Array.isArray(choices) &&
          Number.isInteger(incoming) &&
          incoming >= 0 &&
          incoming < choices.length &&
          Number.isInteger(outgoing) &&
          choices[outgoing] === true &&
          choices.some((legal, i) => legal === true && i !== incoming && i !== outgoing)
        ) {
          positions.push(index);
        }
        // Full overview and step geometries share the vertices at step joins.
        if (!Array.isArray(geometry?.coordinates) || !geometry.coordinates.length) return positions;
        index += geometry.coordinates.length - 1;
      }
    }
    return positions;
  }

  function osrmSignalTopology(legs, points) {
    // The existing point-to-point request has one leg. Do not infer topology
    // across a waypoint without a provider-supplied incoming edge.
    const steps = legs.length === 1 ? legs[0]?.steps : null;
    if (!Array.isArray(steps) || steps[0]?.maneuver?.type !== 'depart' ||
        steps.at(-1)?.maneuver?.type !== 'arrive') return [];
    const samePosition = (coords, index) => Array.isArray(coords) &&
      coords[0] === points[index]?.[1] && coords[1] === points[index]?.[0];
    const angle = (from, to) => (to - from + 540) % 360 - 180;
    const bearing = value => Number.isInteger(value) && value >= 0 && value < 360;
    const result = [];
    let start = 0;
    for (const [stepIndex, step] of steps.entries()) {
      const { maneuver, geometry, intersections } = step ?? {};
      const coordinates = geometry?.coordinates;
      if (!Array.isArray(coordinates) || !coordinates.length ||
          !samePosition(maneuver?.location, start) ||
          !Array.isArray(intersections) || !intersections.length ||
          !samePosition(intersections[0]?.location, start)) return [];
      if (stepIndex === steps.length - 1) {
        return start === points.length - 1 &&
          coordinates.every(point => samePosition(point, start)) ? result : [];
      }
      if (!coordinates.every((point, i) => samePosition(point, start + i))) return [];
      const end = start + coordinates.length - 1;
      let vertex = start;
      for (const [i, intersection] of intersections.entries()) {
        while (vertex < end && !samePosition(intersection?.location, vertex)) vertex++;
        if (vertex >= end) return [];
        const { bearings, entry, in: incoming, out } = intersection;
        if (!Array.isArray(bearings) || !bearings.every(bearing) ||
            !Array.isArray(entry) || entry.length !== bearings.length ||
            !entry.every(allowed => typeof allowed === 'boolean') ||
            !Number.isInteger(out) || entry[out] !== true) return [];
        if (stepIndex === 0 && i === 0) {
          // A departure has no incoming edge, so its alternative exits have
          // no verified side until we are past the departure vertex.
          if (entry.some((allowed, exit) => allowed && exit !== out)) {
            result.push([vertex, true, true, null, null]);
          }
          vertex++;
          continue;
        }
        if (!Number.isInteger(incoming) || !bearing(bearings[incoming]) ||
            result.at(-1)?.[0] >= vertex) return [];
        const approach = (bearings[incoming] + 180) % 360;
        let left = false, right = false;
        for (const [exit, direction] of bearings.entries()) {
          if (!entry[exit] || exit === out || exit === incoming) continue;
          const delta = angle(approach, direction);
          left ||= delta < 0 && delta > -180;
          right ||= delta > 0;
          // An exactly reversed alternative has an unresolved side.
          if (delta === -180) left = right = true;
        }
        let instruction = null, side = null;
        if (i === 0) {
          const { type, modifier } = maneuver;
          const isBend = ['turn', 'continue'].includes(type) &&
            modifier !== 'uturn' && bearings.length === 2;
          const informational = ['new name', 'notification', 'use lane'].includes(type);
          if (!isBend && !informational && !(type === 'continue' && modifier === 'straight')) {
            if (typeof type !== 'string') return [];
            instruction = modifier ? `${type} ${modifier}` : type;
            if (modifier === 'uturn' && bearing(maneuver.bearing_before) &&
                bearing(maneuver.bearing_after)) {
              const delta = angle(maneuver.bearing_before, maneuver.bearing_after);
              if (Math.abs(delta) >= 135 && Math.abs(delta) < 175) {
                side = delta < 0 ? 'left' : 'right';
              }
            } else if (['turn', 'continue', 'end of road', 'fork', 'ramp', 'on ramp', 'off ramp'].includes(type)) {
              if (['left', 'sharp left', 'slight left'].includes(modifier)) side = 'left';
              if (['right', 'sharp right', 'slight right'].includes(modifier)) side = 'right';
            }
          }
        }
        result.push([vertex++, left, right, instruction, side]);
      }
      start = end;
    }
    return [];
  }

  function osrmOutgoingStreetNames(legs, points) {
    const actions = new Set([
      'turn', 'merge', 'ramp', 'on ramp', 'off ramp', 'fork', 'end of road',
      'continue', 'roundabout turn', 'exit roundabout', 'exit rotary',
    ]);
    const names = [];
    let index = 0;
    for (const leg of Array.isArray(legs) ? legs : []) {
      for (const step of Array.isArray(leg?.steps) ? leg.steps : []) {
        if (!step) return [];
        const { maneuver, geometry, name } = step;
        if (maneuver?.type === 'arrive') continue;
        const coordinates = geometry?.coordinates;
        if (!Array.isArray(coordinates) || coordinates.length < 1 ||
            !coordinates.every((point, i) => Array.isArray(point) &&
              points[index + i]?.[0] === point[1] && points[index + i]?.[1] === point[0])) return [];
        if (actions.has(maneuver?.type) &&
            (maneuver.type !== 'continue' || maneuver.modifier !== 'straight') &&
            typeof name === 'string' && name.trim() &&
            maneuver.location?.[0] === points[index][1] &&
            maneuver.location?.[1] === points[index][0]) {
          names.push([index, name.trim()]);
        }
        index += coordinates.length - 1;
      }
    }
    return index === points.length - 1 ? names : [];
  }

  function osrmRouteLaneSigns(legs, points) {
    const signs = [];
    let index = 0;
    for (const leg of Array.isArray(legs) ? legs : []) {
      for (const step of Array.isArray(leg?.steps) ? leg.steps : []) {
        if (!step) return [];
        const { maneuver, geometry, intersections } = step;
        if (maneuver?.type === 'arrive') continue;
        const coordinates = geometry?.coordinates;
        if (!Array.isArray(coordinates) || coordinates.length < 1 ||
            !coordinates.every((point, i) => Array.isArray(point) &&
              points[index + i]?.[0] === point[1] && points[index + i]?.[1] === point[0])) return [];
        const intersection = intersections?.[0];
        const lanes = intersection?.lanes;
        if (index > 0 && Array.isArray(lanes) && lanes.length &&
            intersection.location?.[0] === points[index][1] &&
            intersection.location?.[1] === points[index][0] &&
            maneuver?.location?.[0] === points[index][1] &&
            maneuver?.location?.[1] === points[index][0] &&
            lanes.every((lane) => Array.isArray(lane?.indications) && typeof lane.valid === 'boolean')) {
          const hasRecommendations = lanes.some((lane) => lane.active === true);
          signs.push([index, index, lanes.map((lane) => [
            lane.indications,
            lane.valid,
            lane.valid && (!hasRecommendations || lane.active === true),
          ])]);
        }
        index += coordinates.length - 1;
      }
    }
    return index === points.length - 1 ? signs : [];
  }

  function loadSearchServiceConfig(locale, apiKey, forceRefresh = false) {
    const configKey = `${locale}:${apiKey}`;
    if (forceRefresh) searchConfigPromises.delete(configKey);
    const existing = searchConfigPromises.get(configKey);
    if (existing) return existing;

    const params = new URLSearchParams({ lang: locale, apikey: apiKey });
    const promise = fetch(
      `https://api-maps.yandex.ru/v3/config?${params.toString()}`,
      { cache: 'no-store' }
    )
      .then((response) => {
        if (!response.ok) {
          throw new Error(`search_config_http_${response.status}`);
        }
        return response.json();
      })
      .then((config) => {
        if (!config || typeof config.token !== 'string' || !config.token) {
          throw new Error('search_config_missing_token');
        }
        return config;
      })
      .catch((error) => {
        searchConfigPromises.delete(configKey);
        throw error;
      });
    searchConfigPromises.set(configKey, promise);
    return promise;
  }

  async function searchViaServices(
    text,
    locale,
    apiKey,
    center,
    span,
    retry = true
  ) {
    const config = await loadSearchServiceConfig(locale, apiKey, !retry);
    const callbackName = `jsonp_ymaps3_search_parktrack_${++searchJsonpSequence}`;
    const params = new URLSearchParams({
      lang: locale,
      token: config.token,
      apikey: apiKey,
      text,
      results: '10',
      callback: callbackName,
      origin: 'jsapi3Geocoder',
      geocoder_sco: 'longlat',
    });
    if (center && span) {
      params.set('ll', `${center[0]},${center[1]}`);
      params.set('spn', `${span[0]},${span[1]}`);
      params.set('rspn', '1');
    }

    try {
      return await new Promise((resolve, reject) => {
        const script = document.createElement('script');
        const timeout = setTimeout(() => {
          cleanup();
          reject(new Error('services_search_timeout'));
        }, 4000);

        function cleanup() {
          clearTimeout(timeout);
          try { delete window[callbackName]; } catch (_) {
            window[callbackName] = undefined;
          }
          script.remove();
        }

        window[callbackName] = (payload) => {
          cleanup();
          if (
            payload &&
            payload.status === 'success' &&
            payload.data &&
            Array.isArray(payload.data.features)
          ) {
            resolve(payload.data.features);
          } else {
            reject(new Error('services_search_failed'));
          }
        };
        script.onerror = () => {
          cleanup();
          reject(new Error('services_search_load_failed'));
        };
        script.src =
          `https://api-maps.yandex.ru/services/search/?${params.toString()}`;
        document.head.appendChild(script);
      });
    } catch (error) {
      if (retry) {
        return searchViaServices(text, locale, apiKey, center, span, false);
      }
      throw error;
    }
  }

  function loadRenderingApi(locale) {
    const requestedLocale = normalizeLocale(locale);
    if (renderingApi) return Promise.resolve(renderingApi);
    if (renderingPromise) return renderingPromise;

    const apiKey = serviceApiKey();
    if (!apiKey) return Promise.reject(new Error('missing_api_key'));

    renderingLocale = requestedLocale;
    renderingPromise = new Promise((resolve, reject) => {
      const script = document.createElement('script');
      script.id = 'yandex-maps-rendering';
      script.src = `https://api-maps.yandex.ru/v3/?apikey=${encodeURIComponent(apiKey)}&lang=${requestedLocale}`;
      script.onload = async () => {
        try {
          if (!window.ymaps3) throw new Error('rendering_api_unavailable');
          await window.ymaps3.ready;
          if (routerApiKey() && !routerApiConfigured) {
            try {
              configureRouterApi(window.ymaps3);
            } catch (error) {
              console.warn('Yandex Router API configuration failed:', error);
            }
          }
          renderingApi = window.ymaps3;
          resolve(renderingApi);
        } catch (error) {
          renderingPromise = null;
          reject(error);
        }
      };
      script.onerror = () => {
        renderingPromise = null;
        reject(new Error('rendering_api_load_failed'));
      };
      document.head.appendChild(script);
    });
    return renderingPromise;
  }

  function destroyMapInstance(entry) {
    if (entry.cameraFrame != null) {
      cancelAnimationFrame(entry.cameraFrame);
      entry.cameraFrame = null;
    }
    if (entry.userAnimationFrame != null) {
      cancelAnimationFrame(entry.userAnimationFrame);
      entry.userAnimationFrame = null;
    }
    stopNavigationMotion(entry);
    if (entry.promoFrame != null) {
      cancelAnimationFrame(entry.promoFrame);
      entry.promoFrame = null;
    }
    if (entry.zoneRenderTimer != null) {
      clearTimeout(entry.zoneRenderTimer);
      entry.zoneRenderTimer = null;
    }
    if (entry.map) {
      try { entry.navigationMarkerObject?.destroy(); } catch (e) {}
      try { entry.landingMarkerObject?.destroy(); } catch (e) {}
      try { entry.map.destroy(); } catch (e) {}
    }
    window.parkTrackNavigationMarker?.dispose?.(entry.element);
    entry.map = null;
    entry.schemeLayer = null;
    entry.trafficLayer = null;
    entry.trafficLoading = false;
    entry.zoneGeometryObjects = [];
    entry.zoneMarkerObjects = [];
    entry.zoneFeatures = new Map();
    entry.routeObjects = [];
    entry.alternativeFeatures = new Map();
    entry.positionObjects = [];
    entry.userAccuracyObject = null;
    entry.userMarkerObject = null;
    entry.userMarkerElement = null;
    entry.userMarkerHasHeading = false;
    entry.userMarkerCoordinates = null;
    entry.userAnimationFrame = null;
    entry.userAnimation = null;
    entry.navigationMarkerObject = null;
    entry.landingMarkerObject = null;
    entry.navigationCoordinates = null;
    entry.navigationTarget = null;
    entry.navigationFixId = null;
    entry.navigationBodyRoll = null;
    entry.navigationTrail = null;
    entry.navigationFeatures = new Map();
    entry.destinationMarkerObject = null;
    entry.destinationMarkerElement = null;
    entry.zoneRenderSignature = null;
    entry.renderedZoomBucket = null;
    entry.routeSignature = null;
    entry.renderedRouteZoom = null;
    entry.positionSignature = null;
    entry.lastCameraKey = null;
  }

  function emitCamera(entry, mapInAction = false) {
    if (!entry.map || !entry.map.center || !entry.map.bounds) return false;

    const center = entry.map.center;
    const bounds = entry.map.bounds;
    if (!bounds[0] || !bounds[1]) return false;
    const zoom = entry.map.zoom;
    const azimuth = mapAzimuthDegrees(entry.map);
    const cameraKey = [
      center[0],
      center[1],
      zoom,
      bounds[0][0],
      bounds[0][1],
      bounds[1][0],
      bounds[1][1],
      azimuth,
      mapInAction ? 1 : 0,
      entry.userGestureActive ? 1 : 0,
    ]
      .map((value) => Number(value).toFixed(7))
      .join('|');

    const userGesture = Boolean(entry.userGestureActive);
    entry.center = [...center];
    entry.zoom = zoom;
    if (cameraKey === entry.lastCameraKey) return true;
    entry.lastCameraKey = cameraKey;
    entry.onCamera(JSON.stringify({
      latitude: center[1],
      longitude: center[0],
      zoom,
      west: bounds[0][0],
      south: bounds[0][1],
      east: bounds[1][0],
      north: bounds[1][1],
      azimuth,
      cameraUpdateFinished: !mapInAction,
      userGesture,
    }));
    if (!mapInAction) entry.userGestureActive = false;
    return true;
  }

  function scheduleCameraEmit(entry, mapInAction) {
    if (entry.destroyed) return;
    entry.cameraInAction = Boolean(mapInAction);
    if (entry.cameraFrame != null) return;
    entry.cameraFrame = requestAnimationFrame(() => {
      entry.cameraFrame = null;
      emitCamera(entry, entry.cameraInAction);
    });
  }

  function scheduleZoneRender(entry) {
    if (entry.destroyed || entry.zoneRenderTimer != null) return;
    entry.zoneRenderTimer = setTimeout(() => {
      entry.zoneRenderTimer = null;
      if (entry.latestState) render(entry, entry.latestState);
    }, 400);
  }

  function hidePromoElements(root) {
    if (!root || typeof root.querySelectorAll !== 'function') return;
    for (const selector of promoSelectors) {
      if (typeof root.matches === 'function' && root.matches(selector)) {
        root.style.display = 'none';
        root.style.visibility = 'hidden';
      }
      root.querySelectorAll(selector).forEach((element) => {
        element.style.display = 'none';
        element.style.visibility = 'hidden';
      });
    }
    root.querySelectorAll('*').forEach((element) => {
      if (element.shadowRoot) hidePromoElements(element.shadowRoot);
    });
  }

  function schedulePromoScan(entry, roots) {
    if (entry.destroyed) return;
    for (const root of roots) entry.pendingPromoRoots.add(root);
    if (entry.promoFrame != null) return;
    entry.promoFrame = requestAnimationFrame(() => {
      entry.promoFrame = null;
      const pendingRoots = [...entry.pendingPromoRoots];
      entry.pendingPromoRoots.clear();
      for (const root of pendingRoots) hidePromoElements(root);
    });
  }

  function addObject(entry, object, group) {
    if (!entry.map) return null;
    entry.map.addChild(object);
    entry[group].push(object);
    return object;
  }

  function clearObjectGroup(entry, group) {
    for (const object of entry[group]) {
      try { entry.map.removeChild(object); } catch (_) {}
    }
    entry[group] = [];
  }

  function parkingLinePoints(points) {
    if (points.length < 4) return points;

    const midpoint = (a, b) => [
      (a[0] + b[0]) / 2,
      (a[1] + b[1]) / 2,
    ];
    const distanceSquared = (a, b) =>
      Math.pow(a[0] - b[0], 2) + Math.pow(a[1] - b[1], 2);

    if (
      distanceSquared(points[0], points[1]) <=
      distanceSquared(points[1], points[2])
    ) {
      return [midpoint(points[0], points[1]), midpoint(points[2], points[3])];
    }
    return [midpoint(points[1], points[2]), midpoint(points[3], points[0])];
  }

  const parkingMarkerBaseScaleFactor = 1.3;
  const webParkingMarkerMaxScaleFactor = 0.85;
  // Native marker bitmaps are authored at 2x physical size.
  const parkingMarkerScaleFactor = Math.min(
    webParkingMarkerMaxScaleFactor,
    parkingMarkerBaseScaleFactor *
      2 / Math.max(1, Number(window.devicePixelRatio) || 1)
  );
  const parkingClusterScaleFactor = parkingMarkerScaleFactor * 0.97;
  function parkingMarkerElement(zone, onTap) {
    const el = document.createElement('div');
    el.className = 'parktrack-marker';
    const zIndex = zone.active ? 2300 : zone.candidate ? 2200 : 2100;
    el.style.cssText = `position:absolute;left:0;top:0;transform:translate(-50%,-50%);min-width:${20 * parkingMarkerScaleFactor}px;height:${20 * parkingMarkerScaleFactor}px;box-sizing:border-box;border:0;border-radius:9999px;padding:${2 * parkingMarkerScaleFactor}px ${6 * parkingMarkerScaleFactor}px;background:${zone.stroke};display:flex;align-items:center;justify-content:center;color:${zone.markerTextColor};font:600 ${12 * parkingMarkerScaleFactor}px/${16 * parkingMarkerScaleFactor}px Roboto,Arial,sans-serif;white-space:nowrap;cursor:pointer;box-shadow:0 1px 3px rgba(0,0,0,.1),0 1px 2px rgba(0,0,0,.1);opacity:${zone.markerOpacity ?? 1};z-index:${zIndex}`;
    el.textContent = zone.label == null ? '' : String(zone.label);
    el.onclick = (e) => { e.stopPropagation(); onTap(); };
    return el;
  }

  function ensureUserLocationStyles() {
    if (document.getElementById('parktrack-user-location-styles')) return;
    const style = document.createElement('style');
    style.id = 'parktrack-user-location-styles';
    style.textContent = `
      .parktrack-user-location {
        --heading: -90deg;
        --marker-color: #ff3b30;
        --arrow-color: #d83329;
        position: absolute;
        left: -32px;
        top: -32px;
        width: 64px;
        height: 64px;
        box-sizing: border-box;
        pointer-events: none;
        transform: scale(0.6666666667);
        transform-origin: center;
      }
      .parktrack-user-location__direction {
        position: absolute;
        z-index: 1;
        top: 50%;
        left: 50%;
        width: 30px;
        height: 55px;
        transform: translate(0, -50%) rotate(var(--heading));
        transform-origin: 0 50%;
        background: var(--arrow-color);
        clip-path: polygon(0 18%, 100% 50%, 0 82%, 0 50%);
        filter: drop-shadow(0 2px 2px rgb(0 0 0 / 16%));
      }
      .parktrack-user-location__point {
        position: absolute;
        z-index: 2;
        top: 50%;
        left: 50%;
        width: 36px;
        height: 36px;
        transform: translate(-50%, -50%);
        border: 3px solid rgb(255 255 255 / 92%);
        border-radius: 50%;
        background: #fff;
        box-shadow:
          0 2px 7px rgb(0 0 0 / 25%),
          0 0 0 1px rgb(0 0 0 / 3%);
        box-sizing: border-box;
      }
      .parktrack-user-location__point::after {
        content: "";
        position: absolute;
        inset: 4.5px;
        border-radius: 50%;
        background: var(--marker-color);
        box-shadow:
          inset 0 1px 1px rgb(255 255 255 / 32%),
          0 1px 2px rgb(0 0 0 / 18%);
      }
    `;
    document.head.appendChild(style);
  }

  function mapAzimuthDegrees(map) {
    return Number(map?.azimuth || 0) * 180 / Math.PI;
  }

  function cameraAzimuth(degrees) {
    return (((degrees + 540) % 360) - 180) * Math.PI / 180;
  }

  function normalizedDeviceHeading(event) {
    if (Number.isFinite(event.webkitCompassHeading)) {
      return (Number(event.webkitCompassHeading) + 360) % 360;
    }
    if (!event.absolute || !Number.isFinite(event.alpha)) return null;
    const screenAngle =
      (screen.orientation && Number(screen.orientation.angle)) ||
      Number(window.orientation) ||
      0;
    return (360 - Number(event.alpha) + screenAngle + 360) % 360;
  }

  function attachDeviceHeading(entry) {
    if (entry.orientationHandler || !window.DeviceOrientationEvent) return;
    entry.orientationHandler = (event) => {
      const heading = normalizedDeviceHeading(event);
      if (
        heading == null ||
        Math.abs(heading - (entry.deviceHeading ?? -999)) < 0.5
      ) {
        return;
      }
      entry.deviceHeading = heading;
      if (entry.onHeading) {
        entry.onHeading(heading);
        return;
      }
      entry.positionSignature = null;
      if (entry.latestState) renderPositions(entry, entry.latestState);
    };
    window.addEventListener(
      'deviceorientationabsolute',
      entry.orientationHandler,
      true
    );
    window.addEventListener('deviceorientation', entry.orientationHandler, true);
  }

  async function requestDeviceHeading(entry) {
    const orientation = window.DeviceOrientationEvent;
    if (!orientation) return;
    if (typeof orientation.requestPermission === 'function') {
      try {
        if (await orientation.requestPermission() !== 'granted') return;
      } catch (error) {
        console.warn('Device orientation permission failed:', error);
        return;
      }
    }
    attachDeviceHeading(entry);
  }

  function clusterSize(zoneCount) {
    return Math.min(28 + Math.floor(zoneCount / 4) * 4, 44) *
      parkingClusterScaleFactor;
  }

  function clusterMarkerElement(zones, onTap) {
    const zonesWithAvailability = zones.filter(zone => zone.freeCount != null);
    const freeCount = zonesWithAvailability.reduce(
      (sum, zone) =>
        sum + (zone.isActive ? Math.max(0, Number(zone.freeCount ?? 0)) : 0),
      0
    );
    const hasAvailability = zonesWithAvailability.length > 0;
    const el = document.createElement('div');
    el.className = 'parktrack-cluster';
    const opacity = Math.max(
      ...zones.map(zone => Number(zone.markerOpacity ?? 1))
    );
    const color = !hasAvailability
      ? zones[0].clusterUnknown
      : freeCount === 0
      ? zones[0].clusterFull
      : freeCount <= 2
        ? zones[0].clusterOne
        : zones[0].clusterFree;
    const size = clusterSize(zones.length);
    const fontSize =
      (size >= 38 * parkingClusterScaleFactor ? 19 : 17) *
      parkingClusterScaleFactor / parkingMarkerBaseScaleFactor;
    el.style.cssText = `position:absolute;left:0;top:0;transform:translate(-50%,-50%);width:${size}px;height:${size}px;box-sizing:border-box;border:0;border-radius:9999px;background:${color};display:flex;align-items:center;justify-content:center;text-align:center;color:${zones[0].markerTextColor};font:800 ${fontSize}px/1 Roboto,Arial,sans-serif;cursor:pointer;box-shadow:0 4px 6px -1px rgba(0,0,0,.1),0 2px 4px -2px rgba(0,0,0,.1),0 0 0 2px rgba(255,255,255,.7);opacity:${opacity};z-index:2100`;
    el.textContent = hasAvailability ? String(freeCount) : '';
    el.onclick = (e) => { e.stopPropagation(); onTap(); };
    return el;
  }

  function worldPixel(coordinates, zoom) {
    const longitude = coordinates[0];
    const latitude = Math.max(-85.05112878, Math.min(85.05112878, coordinates[1]));
    const scale = 256 * Math.pow(2, zoom);
    const sinLatitude = Math.sin(latitude * Math.PI / 180);
    return [
      ((longitude + 180) / 360) * scale,
      (0.5 -
        Math.log((1 + sinLatitude) / (1 - sinLatitude)) /
          (4 * Math.PI)) * scale,
    ];
  }

  function clusterZoomBucket(zoom) {
    return Math.floor(Number(zoom || 0) / 0.5) * 0.5;
  }

  function clusterFreeCap(zoom) {
    if (zoom < 7) return 1400;
    if (zoom < 10) return 350;
    if (zoom < 13) return 150;
    return Infinity;
  }

  function connectedParkingGroups(points) {
    const parents = points.map((_, index) => index);
    const cells = new Map();
    const root = (index) => {
      while (parents[index] !== index) {
        parents[index] = parents[parents[index]];
        index = parents[index];
      }
      return index;
    };
    const union = (left, right) => {
      const leftRoot = root(left);
      const rightRoot = root(right);
      if (leftRoot !== rightRoot) parents[rightRoot] = leftRoot;
    };
    for (let index = 0; index < points.length; index++) {
      const point = points[index];
      const cellX = Math.floor(point.pixel[0] / 22);
      const cellY = Math.floor(point.pixel[1] / 22);
      for (let dx = -1; dx <= 1; dx++) {
        for (let dy = -1; dy <= 1; dy++) {
          const neighbours = cells.get(`${cellX + dx}:${cellY + dy}`) || [];
          for (const other of neighbours) {
            const deltaX = points[other].pixel[0] - point.pixel[0];
            const deltaY = points[other].pixel[1] - point.pixel[1];
            if (deltaX * deltaX + deltaY * deltaY <= 22 * 22) {
              union(index, other);
            }
          }
        }
      }
      const key = `${cellX}:${cellY}`;
      const cell = cells.get(key) || [];
      cell.push(index);
      cells.set(key, cell);
    }
    const groups = new Map();
    points.forEach((point, index) => {
      const key = root(index);
      const group = groups.get(key) || [];
      group.push(point);
      groups.set(key, group);
    });
    return [...groups.values()];
  }

  function splitParkingGroupByCap(points, cap) {
    const freeSum = points.reduce(
      (sum, point) =>
        sum + (point.zone.isActive
          ? Math.max(0, Number(point.zone.freeCount || 0))
          : 0),
      0
    );
    if (points.length <= 1 || freeSum <= cap) return [points];
    const xs = points.map(point => point.pixel[0]);
    const ys = points.map(point => point.pixel[1]);
    const splitOnX =
      Math.max(...xs) - Math.min(...xs) >= Math.max(...ys) - Math.min(...ys);
    const sorted = [...points].sort((left, right) => {
      const delta = splitOnX
        ? left.pixel[0] - right.pixel[0]
        : left.pixel[1] - right.pixel[1];
      return delta || Number(left.zone.id) - Number(right.zone.id);
    });
    const midpoint = Math.floor(sorted.length / 2);
    return [
      ...splitParkingGroupByCap(sorted.slice(0, midpoint), cap),
      ...splitParkingGroupByCap(sorted.slice(midpoint), cap),
    ];
  }

  function meanParkingCenter(points) {
    return [
      points.reduce((sum, point) => sum + point.coordinates[0], 0) /
        points.length,
      points.reduce((sum, point) => sum + point.coordinates[1], 0) /
        points.length,
    ];
  }

  function mergeOverlappingParkingGroups(groups, zoom) {
    let current = groups;
    while (current.length > 1) {
      const parents = current.map((_, index) => index);
      const root = (index) => {
        while (parents[index] !== index) {
          parents[index] = parents[parents[index]];
          index = parents[index];
        }
        return index;
      };
      const centers = current.map(group =>
        worldPixel(meanParkingCenter(group), zoom)
      );
      let merged = false;
      for (let left = 0; left < current.length; left++) {
        for (let right = left + 1; right < current.length; right++) {
          const minimumDistance =
            clusterSize(current[left].length) / 2 + 2 +
            clusterSize(current[right].length) / 2 + 2;
          const dx = centers[left][0] - centers[right][0];
          const dy = centers[left][1] - centers[right][1];
          if (Math.hypot(dx, dy) < minimumDistance) {
            const leftRoot = root(left);
            const rightRoot = root(right);
            if (leftRoot !== rightRoot) {
              parents[rightRoot] = leftRoot;
              merged = true;
            }
          }
        }
      }
      if (!merged) return current;
      const next = new Map();
      current.forEach((group, index) => {
        const key = root(index);
        next.set(key, [...(next.get(key) || []), ...group]);
      });
      current = [...next.values()];
    }
    return current;
  }

  function clusterParkingZones(zones, zoom, quantize = true) {
    const effectiveZoom = quantize ? clusterZoomBucket(zoom) : zoom;
    const points = zones
      .filter(zone => Array.isArray(zone.center) && zone.center.length === 2)
      .map(zone => {
        const coordinates = [Number(zone.center[1]), Number(zone.center[0])];
        return {
          zone,
          coordinates,
          pixel: worldPixel(coordinates, effectiveZoom),
        };
      });
    const splitGroups = connectedParkingGroups(points).flatMap(group =>
      splitParkingGroupByCap(group, clusterFreeCap(effectiveZoom))
    );
    const singletonIds = new Set();
    let aggregateGroups = [];
    for (const group of splitGroups) {
      if (group.length === 1) singletonIds.add(group[0].zone.id);
      else aggregateGroups.push(group);
    }
    aggregateGroups = mergeOverlappingParkingGroups(
      aggregateGroups,
      effectiveZoom
    );
    const clusters = aggregateGroups.map(group => {
      const zonesInCluster = group.map(point => point.zone);
      const zoneIds = zonesInCluster.map(zone => zone.id).sort((a, b) => a - b);
      return {
        key: zoneIds.join('-'),
        center: meanParkingCenter(group),
        zoneIds,
        zones: zonesInCluster,
      };
    }).sort((left, right) => left.key.localeCompare(right.key));
    return { zoom: effectiveZoom, clusters, singletonIds };
  }

  const parkingCounterMinZoom = 14;

  function clusterExpansionZoom(zones, clusterZoneIds, currentZoom) {
    const firstZoom = clusterZoomBucket(currentZoom) + 0.5;
    for (let zoom = firstZoom; zoom <= 21; zoom += 0.5) {
      const result = clusterParkingZones(zones, zoom);
      const remainsOneCluster = result.clusters.some(cluster =>
        clusterZoneIds.every(zoneId => cluster.zoneIds.includes(zoneId))
      );
      const hasHiddenSingleton = zoom < parkingCounterMinZoom &&
        clusterZoneIds.some(zoneId => result.singletonIds.has(zoneId));
      if (!remainsOneCluster && !hasHiddenSingleton) return zoom;
    }
    return 21;
  }

  function zonesInsideBounds(zones, bounds) {
    if (!bounds || !bounds[0] || !bounds[1]) return zones;
    const west = Number(bounds[0][0]);
    const east = Number(bounds[1][0]);
    const firstLatitude = Number(bounds[0][1]);
    const secondLatitude = Number(bounds[1][1]);
    if (
      !Number.isFinite(west) ||
      !Number.isFinite(east) ||
      !Number.isFinite(firstLatitude) ||
      !Number.isFinite(secondLatitude)
    ) {
      return zones;
    }
    // YMap bounds use [west, north], [east, south]. Normalize the latitude
    // values as a guard against API/version-specific corner ordering.
    const south = Math.min(firstLatitude, secondLatitude);
    const north = Math.max(firstLatitude, secondLatitude);
    return zones.filter(zone => {
      if (!Array.isArray(zone.center) || zone.center.length !== 2) return false;
      const latitude = Number(zone.center[0]);
      const longitude = Number(zone.center[1]);
      const insideLongitude = west <= east
        ? longitude >= west && longitude <= east
        : longitude >= west || longitude <= east;
      return (
        Number.isFinite(latitude) &&
        Number.isFinite(longitude) &&
        latitude >= south &&
        latitude <= north &&
        insideLongitude
      );
    });
  }

  function zoneFeatureStyle(zone) {
    const isLine = zone.type === 'line' || zone.points.length < 3;
    return {
      stroke: [{
        color: zone.stroke,
        width: zone.active ? (isLine ? 8 : 3) : (isLine ? 6 : 1),
      }],
      fill: isLine ? undefined : zone.fill,
    };
  }

  function accuracyCircleCoordinates(latitude, longitude, radiusMeters) {
    const earthRadiusMeters = 6378137;
    const angularDistance = radiusMeters / earthRadiusMeters;
    const latitudeRadians = latitude * Math.PI / 180;
    const longitudeRadians = longitude * Math.PI / 180;
    const ring = [];
    const segments = 48;

    for (let index = 0; index <= segments; index += 1) {
      const bearing = index * 2 * Math.PI / segments;
      const targetLatitude = Math.asin(
        Math.sin(latitudeRadians) * Math.cos(angularDistance) +
        Math.cos(latitudeRadians) * Math.sin(angularDistance) *
          Math.cos(bearing)
      );
      const targetLongitude = longitudeRadians + Math.atan2(
        Math.sin(bearing) * Math.sin(angularDistance) *
          Math.cos(latitudeRadians),
        Math.cos(angularDistance) -
          Math.sin(latitudeRadians) * Math.sin(targetLatitude)
      );
      const normalizedLongitude =
        ((targetLongitude * 180 / Math.PI + 540) % 360) - 180;
      ring.push([normalizedLongitude, targetLatitude * 180 / Math.PI]);
    }

    return ring;
  }

  function removeMapObject(entry, object) {
    if (!entry.map || !object) return;
    try { entry.map.removeChild(object); } catch (_) {}
  }

  function updateMapObject(object, props) {
    if (!object || typeof object.update !== 'function') return false;
    try {
      object.update(props);
      return true;
    } catch (_) {
      return false;
    }
  }

  function interpolateCoordinates(from, to, t) {
    const clamped = Math.max(0, Math.min(1, t));
    let deltaLon = to[0] - from[0];
    if (deltaLon > 180) deltaLon -= 360;
    if (deltaLon < -180) deltaLon += 360;
    const lon = ((((from[0] + deltaLon * clamped) + 180) % 360) + 360) % 360 - 180;
    return [
      lon,
      from[1] + (to[1] - from[1]) * clamped,
    ];
  }

  function updateUserMarkerHeading(entry, heading) {
    if (!entry.userMarkerElement) return;
    if (Number.isFinite(heading)) {
      const azimuth = mapAzimuthDegrees(entry.map);
      entry.userMarkerElement.style.setProperty(
        '--heading',
        `${heading - azimuth - 90}deg`
      );
    }
  }

  function userAccuracyFeature(latitude, longitude, radiusMeters) {
    return {
      geometry: {
        type: 'Polygon',
        coordinates: [[
          ...accuracyCircleCoordinates(latitude, longitude, radiusMeters),
        ]],
      },
      style: {
        stroke: [{ color: 'rgba(255, 59, 48, 0.60)', width: 2 }],
        fill: 'rgba(255, 59, 48, 0.14)',
      },
    };
  }

  function updateUserAccuracy(entry, latitude, longitude, userAccuracy) {
    const { YMapFeature } = renderingApi;
    if (userAccuracy == null) {
      removeMapObject(entry, entry.userAccuracyObject);
      entry.userAccuracyObject = null;
      return;
    }
    const props = userAccuracyFeature(latitude, longitude, userAccuracy);
    if (entry.userAccuracyObject) {
      if (!updateMapObject(entry.userAccuracyObject, props)) {
        removeMapObject(entry, entry.userAccuracyObject);
        entry.userAccuracyObject = addObject(
          entry,
          new YMapFeature(props),
          'positionObjects'
        );
      }
      return;
    }
    entry.userAccuracyObject = addObject(
      entry,
      new YMapFeature(props),
      'positionObjects'
    );
  }

  function createUserMarkerElement(hasUserHeading, heading) {
    ensureUserLocationStyles();
    const el = document.createElement('div');
    el.className = 'parktrack-user-location';
    el.setAttribute('aria-label', 'Your location');
    el.innerHTML =
      (hasUserHeading
        ? '<span class="parktrack-user-location__direction"></span>'
        : '') +
      '<span class="parktrack-user-location__point"></span>';
    if (hasUserHeading) {
      el.style.setProperty('--heading', `${heading - 90}deg`);
    }
    return el;
  }

  function setUserMarkerCoordinates(entry, coordinates, heading, userAccuracy) {
    if (!entry.userMarkerObject) return;
    if (!updateMapObject(entry.userMarkerObject, { coordinates })) {
      const { YMapMarker } = renderingApi;
      removeMapObject(entry, entry.userMarkerObject);
      entry.userMarkerObject = addObject(
        entry,
        new YMapMarker({ coordinates }, entry.userMarkerElement),
        'positionObjects'
      );
    }
    entry.userMarkerCoordinates = coordinates;
    updateUserMarkerHeading(entry, heading);
    updateUserAccuracy(entry, coordinates[1], coordinates[0], userAccuracy);
  }

  function animateUserMarker(entry, to, heading, userAccuracy) {
    const from = entry.userMarkerCoordinates || to;
    if (entry.userAnimationFrame != null) {
      cancelAnimationFrame(entry.userAnimationFrame);
      entry.userAnimationFrame = null;
    }
    const distance =
      Math.abs(from[0] - to[0]) + Math.abs(from[1] - to[1]);
    if (distance < 0.000001) {
      setUserMarkerCoordinates(entry, to, heading, userAccuracy);
      return;
    }
    entry.userAnimation = {
      from,
      to,
      startedAt: performance.now(),
      duration: 950,
      heading,
      userAccuracy,
    };
    const tick = (now) => {
      if (!entry.userAnimation || entry.destroyed) {
        entry.userAnimationFrame = null;
        return;
      }
      const animation = entry.userAnimation;
      const rawT = (now - animation.startedAt) / animation.duration;
      const t = Math.max(0, Math.min(1, rawT));
      const eased = t < 0.5
        ? 4 * t * t * t
        : 1 - Math.pow(-2 * t + 2, 3) / 2;
      const coordinates = interpolateCoordinates(
        animation.from,
        animation.to,
        eased
      );
      setUserMarkerCoordinates(
        entry,
        coordinates,
        animation.heading,
        animation.userAccuracy
      );
      if (t < 1) {
        entry.userAnimationFrame = requestAnimationFrame(tick);
      } else {
        entry.userAnimationFrame = null;
        entry.userAnimation = null;
      }
    };
    entry.userAnimationFrame = requestAnimationFrame(tick);
  }

  function navigationOutline(dark) {
    return dark ? '#182631' : '#364451';
  }

  function navigationTrailLineProperties(coordinates, color, dark, zIndex = 30) {
    return {
      geometry: { type: 'LineString', coordinates },
      style: {
        zIndex,
        stroke: [
          { color, width: 11 },
          { color: navigationOutline(dark), width: 14 }
        ]
      }
    };
  }

  function longitudeDelta(to, from) {
    return (((to - from + 180) % 360) + 360) % 360 - 180;
  }

  function routeZoomBucket(zoom) {
    return Math.round(zoom * 8) / 8;
  }

  function navigationLineProperties(lines, zoom, mapStyle, zIndex) {
    const { routeWidth, routeOutlineWidth, gradientLength } = mapStyle;
    const bodyWidth = routeWidth - 2 * routeOutlineWidth;
    if (lines.length === 1) {
      const [color, outline, coordinates] = lines[0];
      return {
        geometry: { type: 'LineString', coordinates },
        disableRoundCoordinates: true,
        style: {
          zIndex,
          stroke: [{ color, width: bodyWidth }, { color: outline, width: routeWidth }]
        }
      };
    }

    const { coordinates, bodyPalette, outlinePalette } = routeWithTrafficPalette(
      lines, zoom, gradientLength
    );
    return {
      geometry: { type: 'LineString', coordinates },
      disableRoundCoordinates: true,
      style: {
        zIndex,
        simplificationRate: 0,
        stroke: [
          { palette: bodyPalette, width: bodyWidth, simplifyPalette: false },
          { palette: outlinePalette, width: routeWidth, simplifyPalette: false }
        ]
      }
    };
  }

  function mixRouteColors(from, to, fraction) {
    if (from === to) return from;
    const start = Number.parseInt(from.slice(1, 7), 16);
    const end = Number.parseInt(to.slice(1, 7), 16);
    const channels = [16, 8, 0].map(shift => {
      const a = (start >> shift) & 255;
      const b = (end >> shift) & 255;
      return Math.round(a + (b - a) * fraction).toString(16).padStart(2, '0');
    });
    return `#${channels.join('')}`;
  }

  function pushPaletteColor(palette, color) {
    const previous = palette[palette.length - 1];
    if (previous?.color === color) {
      previous.count++;
    } else {
      palette.push({ color, count: 1 });
    }
  }

  function routeWithTrafficPalette(lines, zoom, transitionPixels) {
    // A single SDK feature gives the whole route continuous joins. Palette
    // counts match the subdivided edges and keep the outline in phase.
    const worldSize = 256 * 2 ** zoom;
    const samplesPerSide = 6;
    const coordinates = [lines[0][2][0]];
    const bodyPalette = [];
    const outlinePalette = [];
    for (let i = 0; i < lines.length; i++) {
      const [color, outline, points] = lines[i];
      const previous = lines[i - 1];
      const next = lines[i + 1];
      const pixels = points.map(point => worldPixel(point, zoom));
      const distances = [0];
      for (let edge = 1; edge < points.length; edge++) {
        const x = longitudeDelta(points[edge][0], points[edge - 1][0]) * worldSize / 360;
        const y = pixels[edge][1] - pixels[edge - 1][1];
        distances.push(distances[edge - 1] + Math.hypot(x, y));
      }
      const length = distances[distances.length - 1];
      const halfWindow = Math.min(transitionPixels, length) / 2;
      const incoming = previous ? halfWindow : 0;
      const outgoing = next ? halfWindow : 0;
      const cuts = [];
      for (let sample = 1; incoming > 0 && sample <= samplesPerSide; sample++) {
        cuts.push(incoming * sample / samplesPerSide);
      }
      for (let sample = 0; outgoing > 0 && sample < samplesPerSide; sample++) {
        cuts.push(length - outgoing * (1 - sample / samplesPerSide));
      }
      const appendEdge = (point, midDistance) => {
        coordinates.push(point);
        if (midDistance < incoming) {
          const t = (1 + midDistance / incoming) / 2;
          pushPaletteColor(bodyPalette, mixRouteColors(previous[0], color, t));
          pushPaletteColor(outlinePalette, mixRouteColors(previous[1], outline, t));
        } else if (midDistance > length - outgoing) {
          const t = (midDistance - length + outgoing) / (2 * outgoing);
          pushPaletteColor(bodyPalette, mixRouteColors(color, next[0], t));
          pushPaletteColor(outlinePalette, mixRouteColors(outline, next[1], t));
        } else {
          pushPaletteColor(bodyPalette, color);
          pushPaletteColor(outlinePalette, outline);
        }
      };
      let cut = 0;
      for (let edge = 1; edge < points.length; edge++) {
        const start = distances[edge - 1];
        const end = distances[edge];
        let edgeStart = start;
        while (cut < cuts.length && cuts[cut] < end) {
          const distance = cuts[cut++];
          if (distance <= edgeStart) continue;
          const t = (distance - start) / (end - start);
          const longitude = interpolateCoordinates(points[edge - 1], points[edge], t)[0];
          const y = pixels[edge - 1][1] + (pixels[edge][1] - pixels[edge - 1][1]) * t;
          const latitude = Math.atan(Math.sinh(Math.PI * (1 - 2 * y / worldSize))) * 180 / Math.PI;
          appendEdge([longitude, latitude], (edgeStart + distance) / 2);
          edgeStart = distance;
        }
        if (end > start) appendEdge(points[edge], (edgeStart + end) / 2);
      }
    }
    return { coordinates, bodyPalette, outlinePalette };
  }

  function longitudeDelta(to, from) {
    return (((to - from + 180) % 360) + 360) % 360 - 180;
  }

  function navigationAnimationPath(points) {
    const scale = Math.cos(points[0][1] * Math.PI / 180);
    const lengths = points.slice(1).map((point, i) =>
      Math.hypot(
        longitudeDelta(point[0], points[i][0]) * scale,
        point[1] - points[i][1]
      )
    );
    return { points, lengths, length: lengths.reduce((sum, length) => sum + length, 0) };
  }

  function animationPathAt({ points, lengths, length }, progress, includeTail = true) {
    let distance = length * progress;
    for (let i = 0; i < lengths.length; i++) {
      if (distance < lengths[i]) {
        return [
          interpolateCoordinates(points[i], points[i + 1], distance / lengths[i]),
          ...(includeTail ? points.slice(i + 1) : [])
        ];
      }
      distance -= lengths[i];
    }
    return points.slice(-1);
  }

  function confirmedPathFrom(coordinates, path) {
    const scale = Math.cos(coordinates[1] * Math.PI / 180);
    let bestDistance = Infinity;
    let closestSegment = 0;
    let closestT = 0;
    for (let i = 0; i < path.length - 1; i++) {
      const start = path[i];
      const end = path[i + 1];
      const x = longitudeDelta(start[0], coordinates[0]) * scale;
      const y = start[1] - coordinates[1];
      const dx = longitudeDelta(end[0], start[0]) * scale;
      const dy = end[1] - start[1];
      const squaredLength = dx * dx + dy * dy;
      if (squaredLength === 0) continue;
      const t = Math.max(0, Math.min(1, -(x * dx + y * dy) / squaredLength));
      const distance = Math.hypot(x + dx * t, y + dy * t);
      if (distance < bestDistance) {
        bestDistance = distance;
        closestSegment = i;
        closestT = t;
      }
    }
    const projected = interpolateCoordinates(
      path[closestSegment], path[closestSegment + 1], closestT
    );
    return { points: [projected, ...path.slice(closestSegment + 1)], distance: bestDistance };
  }


  function setNavigationCoordinates(entry, coordinates) {
    entry.navigationCoordinates = coordinates;
    entry.navigationMarkerObject?.setPosition(coordinates);
    if (entry.latestState) renderSafely(entry, 'route lead', () =>
      updateNavigationTrail(entry, coordinates));
    if (entry.latestState?.navigationDiagnosticEnabled && entry.onNavigationPose) {
      const now = performance.now();
      if (now - (entry.lastNavigationPoseTrace ?? -Infinity) >= 250) {
        entry.lastNavigationPoseTrace = now;
        const camera = entry.map?.center;
        entry.onNavigationPose(JSON.stringify({
          latitude: coordinates[1],
          longitude: coordinates[0],
          heading: entry.visualNavigationBearing ?? entry.latestState.navigation?.[2],
          zoom: entry.map?.zoom,
          tilt: entry.navigationFollowCamera?.tilt,
          cameraLatitude: camera?.[1],
          cameraLongitude: camera?.[0],
          cameraBearing: entry.map ? mapAzimuthDegrees(entry.map) : null,
          following: entry.latestState.navigationFollowing,
          durationMs: entry.navigationCorrectionMs,
          roll: entry.latestState.navigationBodyRoll,
          brakes: entry.latestState.navigationBrakeIntensity,
          headlights: entry.latestState.navigationHeadlightReach,
          signal: entry.latestState.navigationSignal?.[1],
          skippedSamples: entry.skippedNavigationPoseSamples ?? 0,
        }));
        entry.skippedNavigationPoseSamples = 0;
      } else {
        entry.skippedNavigationPoseSamples = (entry.skippedNavigationPoseSamples ?? 0) + 1;
      }
    } else {
      entry.skippedNavigationPoseSamples = 0;
    }
  }

  function updateNavigationTrail(entry, cursor) {
    const state = entry.latestState;
    const lines = state?.navigationLeadLines || [];
    let best = null;
    let run = -1;
    if (cursor) {
      for (let i = 0; i < lines.length; i++) {
        const projection = confirmedPathFrom(cursor, lines[i][2]);
        if (best == null || projection.distance < best.distance) {
          best = projection;
          run = i;
        }
      }
    }
    if (!best || best.distance * 111195 > 6 || !state.navigationMapStyle) {
      if (entry.navigationTrail) removeMapObject(entry, entry.navigationTrail);
      entry.navigationTrail = null;
      return;
    }
    const [color, outline] = lines[run];
    const points = best.points;
    points[0] = cursor;
    const start = points[0], end = points[points.length - 1];
    const clipped = [
      ...(points.length > 2 || start[0] !== end[0] || start[1] !== end[1]
        ? [[color, outline, points]] : []),
      ...lines.slice(run + 1),
    ];
    if (!clipped.length) {
      if (entry.navigationTrail) removeMapObject(entry, entry.navigationTrail);
      entry.navigationTrail = null;
      return;
    }
    const props = navigationLineProperties(
      clipped, routeZoomBucket(entry.map.zoom), state.navigationMapStyle, 30);
    if (entry.navigationTrail) updateMapObject(entry.navigationTrail, props);
    else {
      entry.navigationTrail = new renderingApi.YMapFeature(props);
      entry.map.addChild(entry.navigationTrail);
    }
  }

  function stopNavigationMotion(entry) {
    if (entry.navigationAnimationFrame != null) {
      cancelAnimationFrame(entry.navigationAnimationFrame);
      entry.navigationAnimationFrame = null;
    }
    entry.navigationAnimationPositionAt = null;
  }

  function scheduleNavigationFollow(entry) {
    if (entry.navigationCameraFrame != null || !entry.navigationFollowCamera) return;
    entry.navigationCameraFrame = requestAnimationFrame(now => {
      entry.navigationCameraFrame = null;
      if (!entry.map || entry.userGestureActive || !entry.latestState?.navigationFollowing) {
        entry.navigationCameraTime = null;
        return;
      }
      const desired = entry.navigationFollowCamera;
      if (!desired) return;
      const dt = Math.min(.07, Math.max(.015, (now - (entry.navigationCameraTime ?? now - 32)) / 1000));
      entry.navigationCameraTime = now;
      const marker = entry.navigationCoordinates || entry.navigationTarget || desired.center;
      const center = [marker[0] + desired.offset[0], marker[1] + desired.offset[1]];
      const bearing = entry.latestState.navigation?.[3] && entry.visualNavigationBearing != null
        ? entry.visualNavigationBearing : desired.bearing;
      const zoom = entry.map.zoom;
      const from = entry.map.center;
      const azimuth = mapAzimuthDegrees(entry.map);
      const tilt = Number(entry.map.tilt || 0);
      const angle = longitudeDelta(bearing, azimuth);
      const longitude = longitudeDelta(center[0], from[0]);
      const latitude = center[1] - from[1];
      if (Math.hypot(longitude, latitude) < .000001 && Math.abs(angle) < .25 &&
          Math.abs(zoom - desired.zoom) < .015 && Math.abs(tilt - desired.tilt) < .003) {
        entry.navigationCameraTime = null;
        return;
      }
      const positionBlend = 1 - Math.exp(-dt / .15);
      const lensBlend = 1 - Math.exp(-dt / .32);
      const step = (value, limit) => Math.max(-dt * limit, Math.min(dt * limit, value));
      entry.map.update({
        margin: desired.margin,
        location: {
          center: [from[0] + longitude * positionBlend, from[1] + latitude * positionBlend],
          zoom: zoom + step((desired.zoom - zoom) * lensBlend, 1.65),
          duration: 0,
        },
        camera: {
          azimuth: cameraAzimuth(azimuth + step(angle * (1 - Math.exp(-dt / .16)), 185)),
          tilt: tilt + step((desired.tilt - tilt) * lensBlend, .59),
          duration: 0,
        },
      });
      scheduleNavigationFollow(entry);
    });
  }

  function animateNavigationMarker(entry, target, state, handoff = false) {
    const fixId = state.navigationFixId ?? null;
    const correctionDuration = handoff ? 280 : state.navigationCorrectionMs ?? 280;
    const targetChanged = !entry.navigationTarget?.every((value, i) => value === target[i]);
    if (!targetChanged && entry.navigationFixId === fixId &&
        entry.navigationCorrectionMs === correctionDuration) return;
    stopNavigationMotion(entry);
    entry.navigationTarget = target;
    entry.navigationFixId = fixId;
    entry.navigationCorrectionMs = correctionDuration;
    entry.navigationJitterMeters = state.navigationJitterMeters ?? 0;
    if (!state.navigationLeadLines?.length) entry.visualNavigationBearing = null;
    if (correctionDuration <= 0 || globalThis.document?.hidden) {
      setNavigationCoordinates(entry, target);
      return;
    }

    const start = entry.navigationCoordinates;
    if (!handoff && entry.navigationJitterMeters > 0 &&
        navigationAnimationPath([start, target]).length * 111195 < entry.navigationJitterMeters) {
      if (entry.latestState) setNavigationCoordinates(entry, start);
      return;
    }
    const routePath = state.navigationMotionPath || [];
    const onRoute = targetChanged && routePath.length >= 2;
    const forecastPoints = state.navigationForecastPath || [];
    let forecastMs = forecastPoints.length >= 2 ? state.navigationForecastMs || 0 : 0;
    let forecast = forecastMs > 0 ? navigationAnimationPath(forecastPoints) : null;
    let continuesForecast = false;
    if (forecast?.length > 0) {
      const remaining = confirmedPathFrom(start, forecastPoints);
      // The projection measured distance in latitude degrees at the cursor.
      if (remaining.distance * 111195 <= 1.5) {
        const tail = navigationAnimationPath(remaining.points);
        if (tail.length < forecast.length) {
          continuesForecast = true;
          forecastMs *= tail.length / forecast.length;
          forecast = navigationAnimationPath([start, ...remaining.points.slice(1)]);
        }
      }
    }
    const confirmedPoints = onRoute && !continuesForecast
      ? confirmedPathFrom(start, routePath).points
      : null;
    const correction = navigationAnimationPath(
      confirmedPoints ? [start, ...confirmedPoints.slice(1)] : [start, target]
    );
    const correctionMs = !continuesForecast && correction.length > 0.00000001 ? correctionDuration : 0;
    if (continuesForecast && forecastMs < 1) return;
    if (correctionMs === 0 && !forecast) {
      setNavigationCoordinates(entry, target);
      return;
    }

    const started = performance.now();
    const positionAt = (now) => {
      const elapsed = Math.max(0, now - started);
      if (elapsed < correctionMs) {
        return animationPathAt(correction, elapsed / correctionMs, false)[0];
      }
      if (!forecast) return target;
      const progress = Math.min(1, (elapsed - correctionMs) / forecastMs);
      return animationPathAt(forecast, progress, false)[0];
    };
    entry.navigationAnimationPositionAt = positionAt;
    const tick = (now) => {
      const elapsed = Math.max(0, now - started);
      setNavigationCoordinates(entry, positionAt(now));
      const next = positionAt(now + 30);
      const current = entry.navigationCoordinates;
      const dx = longitudeDelta(next[0], current[0]) * Math.cos(current[1] * Math.PI / 180);
      const dy = next[1] - current[1];
      if (state.navigationLeadLines?.length && state.navigationJitterMeters === 0 &&
          Math.hypot(dx, dy) > 0.0000001) {
        const bearing = (Math.atan2(dx, dy) * 180 / Math.PI + 360) % 360;
        const previous = entry.visualNavigationBearing ?? state.navigation?.[2] ?? bearing;
        entry.visualNavigationBearing = (previous + longitudeDelta(bearing, previous) * .22 + 360) % 360;
        entry.navigationMarkerObject?.setHeading?.(entry.visualNavigationBearing);
      }
      if (state.navigationFollowing && !entry.userGestureActive) scheduleNavigationFollow(entry);
      entry.navigationAnimationFrame = elapsed < correctionMs + forecastMs
        ? requestAnimationFrame(tick)
        : null;
      if (entry.navigationAnimationFrame == null) entry.navigationAnimationPositionAt = null;
    };
    entry.navigationAnimationFrame = requestAnimationFrame(tick);
  }

  function clearNavigationMarker(entry, land = false) {
    stopNavigationMotion(entry);
    updateNavigationTrail(entry, null);
    const marker = entry.navigationMarkerObject;
    const landingOrigin = entry.navigationCoordinates;
    if (land && marker?.beginLanding?.(() => {
      if (entry.landingMarkerObject !== marker) return;
      entry.landingMarkerObject = null;
      renderSafely(entry, 'navigation marker cleanup', () => marker.destroy());
      entry.positionSignature = null;
      if (entry.latestState) {
        renderSafely(entry, 'positions', () => renderPositions(entry, entry.latestState, landingOrigin));
      }
    })) {
      entry.landingMarkerObject = marker;
    } else {
      renderSafely(entry, 'navigation marker cleanup', () => marker?.destroy());
    }
    entry.navigationMarkerObject = null;
    entry.navigationMarkerStartup?.cancel();
    entry.navigationMarkerStartup = null;
    entry.navigationCoordinates = null;
    entry.navigationTarget = null;
    entry.navigationFixId = null;
    entry.navigationBodyRoll = null;
    entry.visualNavigationBearing = null;
    entry.navigationFollowCamera = null;
    if (entry.navigationCameraFrame != null) cancelAnimationFrame(entry.navigationCameraFrame);
    entry.navigationCameraFrame = null;
    entry.navigationCameraTime = null;
  }

  function renderSafely(entry, component, renderComponent) {
    try {
      renderComponent();
    } catch (error) {
      entry.visualErrors ??= new Set();
      if (!entry.visualErrors.has(component)) {
        entry.visualErrors.add(component);
        console.warn(`Yandex map ${component} failed:`, error);
      }
    }
  }

  function failNavigationMarker(entry, error) {
    if (entry.navigationMarkerFailed) return;
    entry.navigationMarkerFailed = true;
    console.warn('Navigation marker overlay failed:', error);
    const landing = entry.landingMarkerObject;
    entry.landingMarkerObject = null;
    renderSafely(entry, 'navigation marker cleanup', () => landing?.destroy());
    clearNavigationMarker(entry);
    entry.positionSignature = null;
    if (entry.latestState) {
      renderSafely(entry, 'positions', () => renderPositions(entry, entry.latestState));
    }
  }

  async function updateTraffic(entry, visible) {
    const wasVisible = entry.trafficVisible;
    entry.trafficVisible = visible;
    if (!entry.map || entry.trafficFailed) return;
    if (entry.trafficLayer) {
      if (wasVisible !== visible) {
        renderSafely(entry, 'traffic', () => entry.trafficLayer.update({ visible }));
      }
      return;
    }
    // The official layer requires a paid JS API tariff. Only attach it on
    // deployments whose map key is provisioned for it.
    if (!visible || entry.trafficLoading ||
        document.querySelector('meta[name="yandex-traffic-layer"]')?.content !== 'enabled') return;
    const map = entry.map;
    entry.trafficLoading = true;
    try {
      trafficModule ??= withTimeout(
        renderingApi.import('@yandex/ymaps3-layers-extra'), 5000, 'traffic_module_timeout');
      const { YMapTrafficLayer } = await trafficModule;
      if (entry.map !== map || !entry.trafficVisible) return;
      const layer = new YMapTrafficLayer({ visible: true });
      map.addChild(layer);
      entry.trafficLayer = layer;
    } catch (error) {
      if (entry.map !== map) return;
      entry.trafficFailed = true;
      console.warn('Yandex map traffic unavailable:', error);
    } finally {
      if (entry.map === map) entry.trafficLoading = false;
    }
  }

  function renderNavigationRoute(entry, state) {
    if (!entry.map || !renderingApi) return;
    const mapStyle = state.navigationMapStyle;
    if (!mapStyle) return;
    const features = entry.navigationFeatures;
    const activeKeys = new Set();
    const updateFeature = (key, signature, buildProps, geometryKey) => {
      activeKeys.add(key);
      const existing = features.get(key);
      if (existing?.signature === signature) return;
      const props = buildProps();
      if (existing) {
        updateMapObject(
          existing.object,
          geometryKey !== undefined && existing.geometryKey === geometryKey
            ? { style: props.style }
            : props
        );
        existing.signature = signature;
        existing.geometryKey = geometryKey;
      } else {
        const object = new renderingApi.YMapFeature(props);
        entry.map.addChild(object);
        features.set(key, { object, signature, geometryKey });
      }
    };

    const lines = state.navigationLines || [];
    if (lines.length) {
      const zoom = lines.length > 1 ? routeZoomBucket(entry.map.zoom) : null;
      updateFeature(
        'route',
        JSON.stringify([zoom, lines, mapStyle]),
        () => navigationLineProperties(lines, zoom, mapStyle, 30)
      );
    }
    for (const maneuver of state.navigationManeuvers || []) {
      const geometryKey = JSON.stringify(maneuver.outline);
      updateFeature(`maneuver-${maneuver.id}`, JSON.stringify([maneuver, mapStyle]), () => ({
        geometry: { type: 'Polygon', coordinates: [maneuver.outline] },
        disableRoundCoordinates: true,
        style: {
          zIndex: maneuver.primary ? 35 : 33,
          simplificationRate: 0,
          fill: mapStyle.arrowFill.slice(0, 7),
          fillOpacity: 1,
          stroke: [{ color: maneuver.outlineColor.slice(0, 7), width: mapStyle.arrowOutlineWidth, opacity: 1 }]
        }
      }), geometryKey);
    }
    for (const [key, feature] of features) {
      if (!activeKeys.has(key)) {
        removeMapObject(entry, feature.object);
        features.delete(key);
      }
    }
    if (entry.navigationCoordinates) updateNavigationTrail(entry, entry.navigationCoordinates);
  }

  function renderRoutes(entry, state) {
    const mapStyle = state.navigationMapStyle;
    if (!mapStyle) return;
    const alternatives = entry.alternativeFeatures ??= new Map();
    const shown = new Set();
    for (const [id, coordinates] of state.alternatives || []) {
      shown.add(id);
      const style = {
        zIndex: 24,
        // Keep alternatives muted, but give each line a small under-stroke so
        // diverging routes remain distinguishable at intersections. The
        // selected route uses zIndex 28+ and therefore stays above it.
        stroke: [
          {
            color: state.theme === 'dark' ? '#182631' : '#ffffff',
            width: mapStyle.routeWidth * .98,
            opacity: .8,
          },
          { color: state.alternativeColor, width: mapStyle.routeWidth * .8 },
        ],
      };
      const existing = alternatives.get(id);
      if (existing) {
        if (existing.color !== state.alternativeColor) {
          updateMapObject(existing.object, {style});
          existing.color = state.alternativeColor;
        }
      } else {
        const object = new renderingApi.YMapFeature({
          geometry: { type: 'LineString', coordinates },
          style,
        });
        entry.map.addChild(object);
        alternatives.set(id, { object, color: state.alternativeColor });
      }
    }
    for (const [id, feature] of alternatives) {
      if (shown.has(id)) continue;
      removeMapObject(entry, feature.object);
      alternatives.delete(id);
    }
    if (state.route?.length >= 2 || state.previewLines?.length) {
      window.parkTrackNavigationMarker?.prepare?.(entry.element);
    }
    const lines = state.previewLines || [];
    const routeZoom = routeZoomBucket(entry.map.zoom);
    entry.renderedRouteZoom = routeZoom;
    const zoom = lines.length > 1 ? routeZoom : null;
    const signature = JSON.stringify([
      mapStyle, zoom, lines, state.route, state.previewFallbackColor, state.previewFallbackOutline
    ]);
    if (signature !== entry.routeSignature) {
      entry.routeSignature = signature;
      const preview = lines.length
        ? lines
        : state.route?.length >= 2
          ? [[state.previewFallbackColor, state.previewFallbackOutline, state.route.map(([lat, lon]) => [lon, lat])]]
          : [];
      if (preview.length) {
        const props = navigationLineProperties(preview, zoom, mapStyle, 28);
        if (entry.routeObjects.length) {
          updateMapObject(entry.routeObjects[0], props);
        } else {
          addObject(entry, new renderingApi.YMapFeature(props), 'routeObjects');
        }
      } else {
        clearObjectGroup(entry, 'routeObjects');
      }
    }
    renderNavigationRoute(entry, state);
  }

  function renderPositions(entry, state, landingOrigin = null) {
    if (!entry.map || !renderingApi) {
      if (!state.navigation && entry.navigationMarkerStartup) clearNavigationMarker(entry);
      return;
    }
    const { YMapMarker } = renderingApi;
    const stateUserHeading =
      state.user && Number.isFinite(state.user[2])
        ? state.user[2]
        : null;
    const effectiveUserHeading = stateUserHeading ?? entry.deviceHeading;
    const hasUserHeading = Number.isFinite(effectiveUserHeading);
    const userAccuracy =
      state.user && Number.isFinite(Number(state.user[3])) &&
      Number(state.user[3]) > 0
        ? Number(state.user[3])
        : null;
    const navigationHeading = state.navigation?.[2] ?? entry.deviceHeading ?? 0;
    const positionSignature = JSON.stringify([
      state.navigation || null,
      state.navigationMarkerLights !== false,
      state.navigationFixId ?? null,
      state.navigationBrakeIntensity ?? 0,
      state.navigationHeadlightReach ?? 1,
      state.navigationCorrectionMs ?? null,
      state.navigationBodyRoll ?? null,
      state.navigationSignal ?? null,
      navigationHeading,
      state.user
        ? [
            state.user[0],
            state.user[1],
            hasUserHeading ? effectiveUserHeading : null,
            userAccuracy,
          ]
        : null,
      state.destination || null,
      mapAzimuthDegrees(entry.map),
    ]);
    if (positionSignature === entry.positionSignature) return;
    entry.positionSignature = positionSignature;

    const navigationExit = !state.navigation ? entry.navigationCoordinates ?? landingOrigin : null;
    if (state.navigation && !entry.navigationMarkerFailed) {
      const coordinates = [state.navigation[1], state.navigation[0]];
      const navigationEntry = !entry.navigationMarkerObject && entry.userMarkerCoordinates;
      try {
        if (entry.landingMarkerObject) {
          entry.landingMarkerObject.destroy();
          entry.landingMarkerObject = null;
        }
        if (!entry.navigationMarkerObject) {
          const start = navigationEntry || coordinates;
          entry.navigationMarkerObject = window.parkTrackNavigationMarker.createOverlay(
            renderingApi, entry.map, entry.element, entry.navigationMarkerStartup,
            error => failNavigationMarker(entry, error), state.navigationMarkerLights !== false,
            lighting => {
              if (entry.latestState?.navigationDiagnosticEnabled) {
                entry.onNavigationPose?.(JSON.stringify({ kind: 'turnSignalLighting', ...lighting }));
              }
            });
          entry.navigationMarkerStartup = entry.navigationMarkerObject.startup;
          entry.navigationMarkerObject.setHeading(navigationHeading);
          setNavigationCoordinates(entry, start);
          entry.navigationTarget = start;
        }
        entry.navigationMarkerObject.setLightsEnabled?.(state.navigationMarkerLights !== false);
        if (entry.visualNavigationBearing == null) {
          entry.navigationMarkerObject.setHeading(navigationHeading);
        }
        entry.navigationMarkerObject.setVisualState?.({
          brakeIntensity: state.navigationMarkerLights === false ? 0 : state.navigationBrakeIntensity ?? 0,
          headlightReach: state.navigationMarkerLights === false ? 1 : state.navigationHeadlightReach ?? 1,
          bodyRoll: state.navigationBodyRoll ?? 0,
        });
        entry.navigationMarkerObject.setManeuverSignal?.(state.navigationSignal);
        animateNavigationMarker(entry, coordinates, state, Boolean(navigationEntry));
      } catch (error) {
        failNavigationMarker(entry, error);
        return;
      }
    } else if (entry.navigationMarkerObject || entry.navigationMarkerStartup) {
      clearNavigationMarker(entry, true);
    }
    if (!state.navigation) entry.navigationMarkerFailed = false;
    const user = state.user || (entry.navigationMarkerFailed ? state.navigation : null);
    if (user && !entry.landingMarkerObject) {
      const coordinates = [Number(user[1]), Number(user[0])];
      if (userAccuracy != null) {
        updateUserAccuracy(entry, coordinates[1], coordinates[0], userAccuracy);
      }
      if (entry.userMarkerObject) {
        if (entry.userMarkerHasHeading !== hasUserHeading) {
          entry.userMarkerElement.innerHTML =
            (hasUserHeading
              ? '<span class="parktrack-user-location__direction"></span>'
              : '') +
            '<span class="parktrack-user-location__point"></span>';
          entry.userMarkerHasHeading = hasUserHeading;
        }
        if (!entry.userMarkerCoordinates) {
          setUserMarkerCoordinates(entry, navigationExit || coordinates,
            effectiveUserHeading, userAccuracy);
          entry.userMarkerElement.style.display = '';
        }
        animateUserMarker(entry, coordinates, effectiveUserHeading, userAccuracy);
      } else {
        entry.userMarkerElement = createUserMarkerElement(
          hasUserHeading,
          effectiveUserHeading
        );
        entry.userMarkerHasHeading = hasUserHeading;
        const start = navigationExit || coordinates;
        entry.userMarkerObject = addObject(entry, new YMapMarker({
          coordinates: start
        }, entry.userMarkerElement), 'positionObjects');
        entry.userMarkerCoordinates = start;
        updateUserMarkerHeading(entry, effectiveUserHeading);
        if (navigationExit) {
          animateUserMarker(entry, coordinates, effectiveUserHeading, userAccuracy);
        }
      }
    } else {
      if (entry.userAnimationFrame != null) {
        cancelAnimationFrame(entry.userAnimationFrame);
        entry.userAnimationFrame = null;
      }
      entry.userAnimation = null;
      removeMapObject(entry, entry.userAccuracyObject);
      entry.userAccuracyObject = null;
      if (entry.userMarkerCoordinates) entry.userMarkerElement.style.display = 'none';
      entry.userMarkerCoordinates = null;
    }
    if (state.destination) {
      const coordinates = [state.destination[1], state.destination[0]];
      if (!entry.destinationMarkerElement) {
        entry.destinationMarkerElement = document.createElement('div');
        entry.destinationMarkerElement.style.cssText = 'position:absolute;left:-16px;top:-35px;width:32px;height:40px;z-index:2300';
        const pin = document.createElement('img');
        pin.width = 32;
        pin.height = 40;
        pin.alt = '';
        pin.draggable = false;
        entry.destinationMarkerElement.appendChild(pin);
      }
      const pin = entry.destinationMarkerElement.firstChild;
      const pinAsset = entry.theme === 'dark' ? 'destination_marker_dark.svg' : 'destination_marker.svg';
      if (pin.getAttribute('src') !== 'assets/assets/' + pinAsset) {
        pin.setAttribute('src', 'assets/assets/' + pinAsset);
      }
      if (entry.destinationMarkerObject) {
        updateMapObject(entry.destinationMarkerObject, { coordinates });
      } else {
        entry.destinationMarkerObject = addObject(entry, new YMapMarker({
          coordinates
        }, entry.destinationMarkerElement), 'positionObjects');
      }
    } else {
      removeMapObject(entry, entry.destinationMarkerObject);
      entry.destinationMarkerObject = null;
    }
  }

  function render(entry, state) {
    entry.latestState = state;
    if (!entry.map || !renderingApi) {
      renderPositions(entry, state);
      return;
    }

    const theme = state.theme === 'dark' ? 'dark' : 'light';
    if (theme !== entry.theme) {
      entry.theme = theme;
      if (entry.schemeLayer) entry.schemeLayer.update({ theme });
    }

    const zones = zonesInsideBounds(state.zones || [], entry.map.bounds);
    const { YMapFeature, YMapMarker } = renderingApi;

    const zoomBucket = clusterZoomBucket(entry.map.zoom);
    const parkingWhileRouting = Boolean(state.navigation || state.route?.length || state.previewLines?.length);
    const zoneRenderSignature = JSON.stringify([
      zoomBucket,
      parkingWhileRouting,
      zones.map(zone => [
        zone.id,
        zone.type,
        zone.points,
        zone.center,
        zone.freeCount,
        zone.isActive,
        zone.fill,
        zone.stroke,
        zone.active,
        zone.candidate,
        zone.markerOpacity,
        zone.markerTextColor,
        zone.clusterFull,
        zone.clusterOne,
        zone.clusterFree,
        zone.clusterUnknown,
      ]),
    ]);
    if (zoneRenderSignature !== entry.zoneRenderSignature) {
      entry.zoneRenderSignature = zoneRenderSignature;
      entry.renderedZoomBucket = zoomBucket;
      clearObjectGroup(entry, 'zoneGeometryObjects');
      clearObjectGroup(entry, 'zoneMarkerObjects');
      entry.zoneFeatures.clear();
      const clustering = clusterParkingZones(zones, zoomBucket);
      const singletonZones = zones.filter(zone =>
        clustering.singletonIds.has(zone.id)
      );
      for (const zone of zones) {
        if (!zone.points || zone.points.length < 2) continue;
        const isLine = zone.type === 'line' || zone.points.length < 3;
        const geometryPoints = isLine
          ? parkingLinePoints(zone.points)
          : zone.points;
        const coords = geometryPoints.map(p => [p[1], p[0]]);
        const feature = new YMapFeature({
          geometry: isLine
            ? { type: 'LineString', coordinates: coords }
            : { type: 'Polygon', coordinates: [coords] },
          style: zoneFeatureStyle(zone),
          onClick: parkingWhileRouting || clustering.singletonIds.has(zone.id)
            ? () => {
                entry.zoneTapAt = performance.now();
                entry.onZoneTap(zone.id);
              }
            : undefined
        });
        entry.zoneFeatures.set(zone.id, feature);
        addObject(entry, feature, 'zoneGeometryObjects');
      }

      if (zoomBucket >= parkingCounterMinZoom) {
        for (const zone of singletonZones) {
          addObject(entry, new YMapMarker(
            { coordinates: [zone.center[1], zone.center[0]] },
            parkingMarkerElement(zone, () => {
              entry.zoneTapAt = performance.now();
              entry.onZoneTap(zone.id);
            })
          ), 'zoneMarkerObjects');
        }
      }
      for (const cluster of clustering.clusters) {
        addObject(entry, new YMapMarker(
          { coordinates: cluster.center },
          clusterMarkerElement(
            cluster.zones,
            () => entry.map.setLocation({
              center: cluster.center,
              zoom: clusterExpansionZoom(
                zones,
                cluster.zoneIds,
                entry.map.zoom
              ),
              duration: 300,
            })
          )
        ), 'zoneMarkerObjects');
      }
    }

    renderSafely(entry, 'routes', () => renderRoutes(entry, state));
    renderSafely(entry, 'positions', () => renderPositions(entry, state));
    updateTraffic(entry, state.trafficVisible === true);
  }

  async function initializeMap(entry) {
    if (entry.destroyed || entry.initializing) return;
    entry.initializing = true;
    try {
      const api = await loadRenderingApi(entry.locale);
      if (entry.destroyed) return;
      entry.map = new api.YMap(entry.element, {
        location: { center: entry.center, zoom: entry.zoom },
        theme: entry.theme,
        behaviors: [
          'drag',
          'scrollZoom',
          'pinchZoom',
          'pinchRotate',
          'mouseRotate',
          'mouseTilt',
          'panTilt',
          'dblClick'
        ]
      });
      entry.schemeLayer = new api.YMapDefaultSchemeLayer({ theme: entry.theme });
      entry.map.addChild(entry.schemeLayer);
      entry.map.addChild(new api.YMapDefaultFeaturesLayer());
      entry.map.addChild(new api.YMapListener({
        onUpdate: ({ mapInAction }) => {
          scheduleCameraEmit(entry, mapInAction);
          scheduleZoneRender(entry);
          entry.navigationMarkerObject?.requestRender();
          entry.landingMarkerObject?.requestRender();
          if (entry.latestState) {
            renderSafely(entry, 'positions', () => renderPositions(entry, entry.latestState));
          }
          const zoomBucket = clusterZoomBucket(entry.map.zoom);
          if (
            entry.latestState &&
            zoomBucket !== entry.renderedZoomBucket
          ) {
            renderSafely(entry, 'map objects', () => render(entry, entry.latestState));
          } else if (entry.latestState &&
              (entry.latestState.previewLines?.length > 1 || entry.latestState.navigationLines?.length > 1) &&
              routeZoomBucket(entry.map.zoom) !== entry.renderedRouteZoom) {
            renderSafely(entry, 'routes', () => renderRoutes(entry, entry.latestState));
          }
        },
        onClick: (_, event) => {
          if (performance.now() - (entry.zoneTapAt || 0) > 80) {
            entry.onMapTap(event?.coordinates?.[0] ?? null, event?.coordinates?.[1] ?? null);
          }
        },
      }));
      // Ensure initial camera is emitted once map is ready and has bounds
      let attempts = 0;
      const checkBounds = () => {
        if (entry.destroyed) return;
        if (emitCamera(entry)) return;
        if (attempts++ < 20) setTimeout(checkBounds, 150);
      };
      checkBounds();
    } catch (e) {
      console.error('Map init fail:', e);
      destroyMapInstance(entry);
      entry.onError('map_load');
      return;
    } finally {
      entry.initializing = false;
    }
    if (entry.latestState) {
      renderSafely(entry, 'map objects', () => render(entry, entry.latestState));
    }
  }

  window.parkTrackYandexMaps = {
    create(element, locale, theme, onCamera, onZoneTap, onMapTap, onError, onHeading, onNavigationPose) {
      const elementId = element.id;
      const entry = {
        element, locale: normalizeLocale(locale), theme,
        onCamera, onZoneTap, onMapTap, onError, onHeading, onNavigationPose,
        map: null,
        zoneGeometryObjects: [],
        zoneMarkerObjects: [],
        zoneFeatures: new Map(),
        routeObjects: [],
        positionObjects: [],
        userAccuracyObject: null,
        userMarkerObject: null,
        userMarkerElement: null,
        userMarkerHasHeading: false,
        userMarkerCoordinates: null,
        userAnimationFrame: null,
        userAnimation: null,
        navigationMarkerObject: null,
        navigationFeatures: new Map(),
        destinationMarkerObject: null,
        destinationMarkerElement: null,
        center: [...defaultCenter],
        zoom: defaultZoom,
        pendingPromoRoots: new Set(),
        cameraFrame: null,
        cameraInAction: false,
        zoneRenderTimer: null,
        promoFrame: null,
        zoneTapAt: 0,
        userGestureActive: false,
        latestStateJson: null,
        destroyed: false,
      };
      entries.set(elementId, entry);
      entry.suspendNavigationMotion = () => {
        if (!document.hidden || !entry.navigationMarkerObject || !entry.navigationTarget) return;
        stopNavigationMotion(entry);
        setNavigationCoordinates(entry, entry.navigationTarget);
      };
      document.addEventListener('visibilitychange', entry.suspendNavigationMotion);

      let pointerTracking = false;
      const markUserGesture = () => { entry.userGestureActive = true; };
      const startPointerTracking = () => { pointerTracking = true; };
      const stopPointerTracking = () => { pointerTracking = false; };
      const markPointerMove = () => {
        if (pointerTracking) markUserGesture();
      };
      element.addEventListener('pointerdown', startPointerTracking, { passive: true });
      element.addEventListener('pointermove', markPointerMove, { passive: true });
      element.addEventListener('pointerup', stopPointerTracking, { passive: true });
      element.addEventListener('pointercancel', stopPointerTracking, { passive: true });
      element.addEventListener('touchmove', markUserGesture, { passive: true });
      element.addEventListener('wheel', markUserGesture, { passive: true });
      element.addEventListener('dblclick', markUserGesture, { passive: true });
      entry.detachGestureListeners = () => {
        element.removeEventListener('pointerdown', startPointerTracking);
        element.removeEventListener('pointermove', markPointerMove);
        element.removeEventListener('pointerup', stopPointerTracking);
        element.removeEventListener('pointercancel', stopPointerTracking);
        element.removeEventListener('touchmove', markUserGesture);
        element.removeEventListener('wheel', markUserGesture);
        element.removeEventListener('dblclick', markUserGesture);
      };

      const observer = new MutationObserver((mutations) => {
        const addedRoots = [];
        for (const mutation of mutations) {
          for (const node of mutation.addedNodes) {
            if (node.nodeType === Node.ELEMENT_NODE) addedRoots.push(node);
          }
        }
        if (addedRoots.length) schedulePromoScan(entry, addedRoots);
      });
      observer.observe(element, { childList: true, subtree: true });
      entry.observer = observer;
      schedulePromoScan(entry, [element]);

      initializeMap(entry);
      attachDeviceHeading(entry);
    },
    update(id, state) {
      const entry = entries.get(id);
      if (!entry || state === entry.latestStateJson) return;
      entry.latestStateJson = state;
      renderSafely(entry, 'map objects', () => render(entry, JSON.parse(state)));
    },
    updatePosition(id, state) {
      const entry = entries.get(id);
      if (!entry) return;
      const positions = JSON.parse(state);
      entry.latestStateJson = null;
      Object.assign(entry.latestState ??= {}, positions);
      if ('navigationLines' in positions || 'navigationLeadLines' in positions ||
          'navigationManeuvers' in positions) {
        renderSafely(entry, 'routes', () => renderNavigationRoute(entry, entry.latestState));
      }
      renderSafely(entry, 'positions', () => renderPositions(entry, entry.latestState));
    },
    move(id, lat, lon, zoom) {
      const entry = entries.get(id);
      if (entry && entry.map) entry.map.setLocation({ center: [lon, lat], zoom, duration: 300 });
    },
    setZoom(id, z, durationMilliseconds) {
      const entry = entries.get(id);
      if (entry && entry.map) {
        entry.map.setLocation({
          zoom: z,
          duration: Math.max(0, Number(durationMilliseconds) || 0)
        });
      }
    },
    resetNorth(id) {
      const entry = entries.get(id);
      if (entry && entry.map) {
        entry.map.setCamera({ azimuth: 0, tilt: 0, duration: 400 });
      }
    },
    requestHeading(id) {
      const entry = entries.get(id);
      if (entry) requestDeviceHeading(entry);
    },
    fitBounds(id, south, west, north, east, azimuth, top, right, bottom, left) {
      const entry = entries.get(id);
      if (entry && entry.map) {
        entry.map.update({
          margin: [top || 0, right || 0, bottom || 0, left || 0]
        });
        entry.map.setLocation({
          bounds: [[west, south], [east, north]],
          duration: 600
        });
        entry.map.setCamera({ azimuth: cameraAzimuth(azimuth), duration: 600 });
      }
    },
    setCamera(id, lat, lon, zoom, azimuth, top, right, bottom, left) {
      const entry = entries.get(id);
      if (entry && entry.map) {
        entry.map.update({
          margin: [top || 0, right || 0, bottom || 0, left || 0]
        });
        entry.map.setLocation({
          center: [lon, lat],
          zoom,
          duration: 600
        });
        entry.map.setCamera({ azimuth: cameraAzimuth(azimuth), duration: 600 });
      }
    },
    focus(id, lat, lon, zoom, top, right, bottom, left) {
      const entry = entries.get(id);
      if (entry && entry.map) {
        entry.map.update({
          margin: [top || 0, right || 0, bottom || 0, left || 0]
        });
        entry.map.setLocation({
          center: [lon, lat],
          zoom,
          duration: 600
        });
      }
    },
    follow(
      id,
      lat,
      lon,
      zoom,
      azimuth,
      top,
      right,
      bottom,
      left,
      durationMilliseconds,
      tiltDegrees = 0
    ) {
      const entry = entries.get(id);
      if (entry && entry.map) {
        const duration = Math.max(0, Number(durationMilliseconds) || 0);
        const tilt = Math.max(0, Math.min(50, Number(tiltDegrees) || 0)) * Math.PI / 180;
        const margin = [top || 0, right || 0, bottom || 0, left || 0];
        if (entry.latestState?.navigationFollowing && entry.navigationTarget) {
          const [markerLon, markerLat] = entry.navigationTarget;
          entry.navigationFollowCamera = {
            center: [lon, lat],
            offset: [longitudeDelta(lon, markerLon), lat - markerLat],
            bearing: azimuth,
            zoom,
            tilt,
            margin,
          };
          entry.map.update({ margin });
          scheduleNavigationFollow(entry);
          return;
        }
        const held = entry.navigationMarkerObject && entry.navigationJitterMeters > 0
          ? entry.navigationCoordinates : null;
        const center = entry.navigationAnimationPositionAt?.(performance.now() + duration) || held || [lon, lat];
        const camera = { azimuth: cameraAzimuth(azimuth), tilt };
        entry.map.update({
          margin,
          location: { center, zoom, duration },
          camera: { ...camera, duration },
        });
      }
    },
    retry(id) {
      const entry = entries.get(id);
      if (!entry) return;
      entry.center = entry.map ? [...entry.map.center] : [...entry.center];
      entry.zoom = entry.map ? entry.map.zoom : entry.zoom;
      destroyMapInstance(entry);
      entry.destroyed = false;
      initializeMap(entry);
    },
    destroy(id) {
      const entry = entries.get(id);
      if (entry) {
        entry.destroyed = true;
        entry.navigationMarkerStartup?.cancel();
        if (entry.orientationHandler) {
          window.removeEventListener(
            'deviceorientationabsolute',
            entry.orientationHandler,
            true
          );
          window.removeEventListener(
            'deviceorientation',
            entry.orientationHandler,
            true
          );
        }
        if (entry.observer) entry.observer.disconnect();
        document.removeEventListener('visibilitychange', entry.suspendNavigationMotion);
        if (entry.detachGestureListeners) entry.detachGestureListeners();
        destroyMapInstance(entry);
        entries.delete(id);
      }
    },
    async route(fLat, fLon, tLat, tLon, signal, multiple = false, heading = null) {
      if (!lngLatPoint([fLon, fLat]) || !lngLatPoint([tLon, tLat])) {
        return JSON.stringify({ error: 'invalid_route_coordinates' });
      }
      if (document.querySelector('meta[name="yandex-v21-traffic-routing"]')?.content === 'enabled') {
        try {
          const route = await routeViaYandexV21([fLat, fLon], [tLat, tLon], signal);
          if (!multiple || matchesDepartureHeading(route, heading)) return JSON.stringify(route);
        } catch (error) {
          if (signal?.aborted) return '{}';
          console.warn('Yandex Maps v2.1 traffic routing failed; trying the configured fallback.');
        }
      }
      if (routerApiKey()) {
        try {
          const api = await withTimeout(loadRenderingApi(renderingLocale || 'ru_RU'),
            yandexRouteTimeoutMs, 'ymaps3_load_timeout', signal);
          if (typeof api.route !== 'function') {
            throw new Error('ymaps3_route_unavailable');
          }
          configureRouterApi(api);
          const responses = await withTimeout(
            api.route({
              points: [[fLon, fLat], [tLon, tLat]],
              type: 'driving',
            }),
            yandexRouteTimeoutMs,
            'ymaps3_route_timeout',
            signal
          );
          const convert = (response) => {
            const feature = response?.toRoute?.();
            const points = drivingLine(feature?.geometry, 'ymaps3');
            const properties = feature.properties || {};
            return {
              points,
              roadStart: points[0],
              duration: Number(properties.duration) || 0,
              distance: Number(properties.length) || 0,
              hasTolls: properties.flags?.hasTolls === true,
            };
          };
          if (!multiple) {
            return JSON.stringify(convert(Array.isArray(responses) ? responses[0] : null));
          }
          const routes = validRouteOptions(responses, convert)
            .filter(route => matchesDepartureHeading(route, heading));
          if (!routes.length) throw new Error('ymaps3_invalid_geometry');
          return JSON.stringify({ routes });
        } catch (error) {
          if (signal?.aborted) return '{}';
          console.warn('Yandex Maps v3 routing failed; trying OSRM.');
        }
      }
      try {
        return JSON.stringify(await routeViaOsrm(fLat, fLon, tLat, tLon, signal, multiple, heading));
      } catch (error) {
        if (signal?.aborted) return '{}';
        const category = error.name === 'AbortError' ? 'routing_timeout'
          : error instanceof TypeError ? 'routing_network'
          : error.message === 'osrm_invalid_geometry' ||
            /^osrm_http_\d{3}_[A-Za-z_]+$/.test(error.message) ? error.message
          : 'osrm_route_failed';
        return JSON.stringify({ error: category });
      }
    },
    async suggest(text, s, w, n, e) {
      const query = String(text || '').trim();
      if (!query) return '[]';

      const hasBounds =
        Number.isFinite(s) &&
        Number.isFinite(w) &&
        Number.isFinite(n) &&
        Number.isFinite(e) &&
        n > s &&
        e > w;
      const locale = normalizeLocale(renderingLocale || 'ru_RU');
      const mapsApiKey = serviceApiKey();

      // Search twice: strictly inside the current viewport for local priority,
      // then without bounds so a city or organization elsewhere is still found.
      try {
        if (!mapsApiKey) throw new Error('missing_api_key');
        const searchLocale = serviceSearchLocale(locale);
        const localCenter = hasBounds
          ? [(w + e) / 2, (s + n) / 2]
          : null;
        const localSpan = hasBounds
          ? [
              Math.min(Math.max(e - w, 0.001), 3),
              Math.min(Math.max(n - s, 0.001), 2),
            ]
          : null;
        const localRequest = hasBounds
          ? searchViaServices(
              query,
              searchLocale,
              mapsApiKey,
              localCenter,
              localSpan
            ).catch((error) => {
              console.warn('Local Yandex services search failed:', error);
              return [];
            })
          : Promise.resolve([]);
        const globalRequest = searchViaServices(
          query,
          searchLocale,
          mapsApiKey,
          null,
          null
        ).catch((error) => {
          console.warn('Global Yandex services search failed:', error);
          return [];
        });
        const [localFeatures, globalFeatures] = await Promise.all([
          localRequest,
          globalRequest,
        ]);

        const seen = new Set();
        const items = [];
        for (const feature of [
          ...(Array.isArray(localFeatures) ? localFeatures : []),
          ...(Array.isArray(globalFeatures) ? globalFeatures : []),
        ]) {
          const properties = feature && feature.properties;
          const company = properties && properties.CompanyMetaData;
          const geometry =
            feature &&
            (feature.geometry ||
              (Array.isArray(feature.geometries) && feature.geometries[0]));
          const coordinates =
            geometry && geometry.type === 'Point' && geometry.coordinates;
          if (!properties || !Array.isArray(coordinates)) continue;

          const longitude = Number(coordinates[0]);
          const latitude = Number(coordinates[1]);
          if (!Number.isFinite(latitude) || !Number.isFinite(longitude)) continue;

          const title =
            (company && company.name) ||
            properties.name ||
            properties.description ||
            query;
          const subtitle =
            (company && company.address) ||
            properties.description ||
            null;
          const dedupeKey = [
            (company && company.id) || properties.id || title.toLocaleLowerCase(),
            latitude.toFixed(6),
            longitude.toFixed(6),
          ].join('|');
          if (seen.has(dedupeKey)) continue;
          seen.add(dedupeKey);
          items.push({
            title,
            subtitle: subtitle && subtitle !== title ? subtitle : null,
            searchText: [title, subtitle].filter(Boolean).join(', '),
            latitude,
            longitude,
          });
        }
        if (items.length) return JSON.stringify(items);
      } catch (error) {
        console.warn('Yandex services search failed, using geocoder fallback:', error);
      }

      // Address-only fallback for cases where the JS API search service is
      // temporarily unavailable.
      if (mapsApiKey) {
        try {
          const params = new URLSearchParams({
            apikey: mapsApiKey,
            geocode: query,
            format: 'json',
            lang: locale,
            results: '20',
          });
          if (hasBounds) {
            params.set('bbox', `${w},${s}~${e},${n}`);
            params.set('rspn', '0');
          }

          const response = await fetch(
            `https://geocode-maps.yandex.ru/v1/?${params.toString()}`
          );
          if (!response.ok) throw new Error(`geocoder_http_${response.status}`);

          const data = await response.json();
          const members =
            data &&
            data.response &&
            data.response.GeoObjectCollection &&
            data.response.GeoObjectCollection.featureMember;
          if (Array.isArray(members)) {
            const items = members
              .map((member) => {
                const object = member && member.GeoObject;
                const position = object && object.Point && object.Point.pos;
                if (!object || typeof position !== 'string') return null;

                const coordinates = position.split(/\s+/).map(Number);
                const longitude = coordinates[0];
                const latitude = coordinates[1];
                if (!Number.isFinite(latitude) || !Number.isFinite(longitude)) {
                  return null;
                }

                const title = object.name || object.description || query;
                const subtitle =
                  object.description && object.description !== title
                    ? object.description
                    : null;
                return {
                  title,
                  subtitle,
                  searchText: [title, subtitle].filter(Boolean).join(', '),
                  latitude,
                  longitude,
                };
              })
              .filter(Boolean);
            if (items.length) return JSON.stringify(items);
          }
        } catch (error) {
          console.warn('Yandex HTTP geocoder failed:', error);
        }
      }

      try {
        const api = await loadLegacyApi();
        await withTimeout(api.ready(), yandexRouteTimeoutMs, 'ymaps21_ready_timeout');
        const options = { results: 20 };
        if (hasBounds) {
          options.boundedBy = [[s, w], [n, e]];
          options.strictBounds = false;
        }
        const result = await api.geocode(query, options);
        const geoObjects = result && result.geoObjects;
        const items = [];
        if (geoObjects) {
          for (let i = 0; i < geoObjects.getLength(); i++) {
            const geoObject = geoObjects.get(i);
            const properties = geoObject.properties;
            const coordinates = geoObject.geometry.getCoordinates();
            if (!coordinates || coordinates.length < 2) continue;
            const title =
              properties.get('name') ||
              properties.get('text') ||
              query;
            const description = properties.get('description');
            items.push({
              title,
              subtitle: description && description !== title ? description : null,
              searchText: [title, description].filter(Boolean).join(', '),
              latitude: coordinates[0],
              longitude: coordinates[1],
            });
          }
        }
        return JSON.stringify(items);
      } catch (error) {
        console.error('Yandex place search failed:', error);
        return '[]';
      }
    },
    async geocode(text, s, w, n, e) {
      try {
        const api = await loadLegacyApi();
        await withTimeout(api.ready(), yandexRouteTimeoutMs, 'ymaps21_ready_timeout');
        const options = { results: 1 };
        if (Math.abs(n - s) > 0.0001 && Math.abs(e - w) > 0.0001) {
          options.boundedBy = [[s, w], [n, e]];
        }
        const result = await api.geocode(text, options);
        const coordinates = result.geoObjects.get(0)?.geometry.getCoordinates();
        return coordinates ? JSON.stringify({ latitude: coordinates[0], longitude: coordinates[1] }) : 'null';
      } catch (error) {
        console.error('Geocode error:', error);
        return 'null';
      }
    }
  };
})();
