(function() {
    const entries = new Map();
    const API_KEY = '8177fb59-0ad8-4b24-8045-22878697dfbd';
    let currentLocale = null;
    let apiReadyPromise = null;

    function loadApi(locale) {
        // Yandex Maps 3.0 locale format is usually 'ru_RU' or 'en_US'
        const ymapsLocale = locale || 'ru_RU';
        if (currentLocale === ymapsLocale && apiReadyPromise) return apiReadyPromise;

        currentLocale = ymapsLocale;
        apiReadyPromise = new Promise((resolve, reject) => {
            const existing = document.getElementById('ymaps-api-script');
            if (existing) existing.remove();

            window.ymaps3 = undefined;

            const script = document.createElement('script');
            script.id = 'ymaps-api-script';
            script.src = `https://api-maps.yandex.ru/v3/?apikey=${API_KEY}&lang=${ymapsLocale}`;
            script.onload = async () => {
                try {
                    await ymaps3.ready;
                    // Pre-import common modules
                    await ymaps3.import('@yandex/ymaps3-markers@0.0.1');
                    resolve();
                } catch (e) {
                    reject(e);
                }
            };
            script.onerror = reject;
            document.head.appendChild(script);
        });
        return apiReadyPromise;
    }

    async function ensureApi(locale) {
        await loadApi(locale);
    }

    function emitCamera(entry) {
        if (!entry.map) return;
        const location = entry.map.location;
        // In 3.0 location.bounds might not be always present or in a different format
        // We calculate them if needed or use what's available
        const center = location.center; // [lng, lat]
        const zoom = location.zoom;

        entry.onCamera(JSON.stringify({
            latitude: center[1],
            longitude: center[0],
            zoom: zoom,
            // For now sending rough bounds if missing
            west: center[0] - 0.1,
            south: center[1] - 0.1,
            east: center[0] + 0.1,
            north: center[1] + 0.1
        }));
    }

    function parkingLinePoints(points) {
        if (points.length < 4) return points;
        const distance = (a, b) => Math.hypot(a[0] - b[0], a[1] - b[1]);
        const midpoint = (a, b) => [(a[0] + b[0]) / 2, (a[1] + b[1]) / 2];
        if (distance(points[0], points[1]) <= distance(points[1], points[2])) {
            return [midpoint(points[0], points[1]), midpoint(points[2], points[3])];
        }
        return [midpoint(points[1], points[2]), midpoint(points[3], points[0])];
    }

    async function render(entry, state) {
        if (state.locale && state.locale !== currentLocale) {
            console.log('Reloading Yandex Maps for new locale:', state.locale);
            // This would require a component-level reload in Flutter to be clean.
        }

        if (!entry.map) {
            entry.pendingState = state;
            return;
        }

        if (state.theme) {
            entry.map.update({ theme: state.theme });
        }

        // Clean up previous objects
        entry.objects.forEach(obj => entry.map.removeChild(obj));
        entry.objects = [];

        const {YMapMarker, YMapFeature} = ymaps3;

        for (const zone of state.zones || []) {
            if (!zone.points || zone.points.length < 2) continue;

            let feature;
            if (zone.type === 'line' || zone.points.length < 3) {
                const linePoints = parkingLinePoints(zone.points).map(p => [p[1], p[0]]);
                feature = new YMapFeature({
                    geometry: { type: 'LineString', coordinates: linePoints },
                    style: { stroke: [{ color: zone.candidate ? '#ffffff' : zone.color, width: zone.candidate ? 9 : 6 }] },
                    onClick: () => entry.onZoneTap(zone.id)
                });
            } else {
                const polyPoints = [zone.points.map(p => [p[1], p[0]])];
                feature = new YMapFeature({
                    geometry: { type: 'Polygon', coordinates: polyPoints },
                    style: { fill: zone.color + '80', stroke: [{ color: zone.candidate ? '#ffffff' : zone.color, width: zone.candidate ? 4 : 2 }] },
                    onClick: () => entry.onZoneTap(zone.id)
                });
            }
            entry.map.addChild(feature);
            entry.objects.push(feature);

            const marker = new YMapMarker({
                coordinates: [zone.center[1], zone.center[0]],
                onClick: () => entry.onZoneTap(zone.id)
            }, (element) => {
                const div = document.createElement('div');
                div.style.cssText = `position:absolute;left:-12px;top:-12px;width:24px;height:24px;box-sizing:border-box;border:0.7px solid #fff;border-radius:50%;background:${zone.color};display:flex;align-items:center;justify-content:center;color:#fff;font-family:Roboto,Arial,sans-serif;font-size:9.5px;font-weight:700;line-height:1`;
                div.innerText = zone.label || '';
                element.appendChild(div);
                return element;
            });
            entry.map.addChild(marker);
            entry.objects.push(marker);
        }

        if (state.route && state.route.length >= 2) {
            const routeCoords = state.route.map(p => [p[1], p[0]]);
            const routeFeature = new YMapFeature({
                geometry: { type: 'LineString', coordinates: routeCoords },
                style: { stroke: [{ color: '#ffffff', width: 8, opacity: 0.5 }, { color: '#2196f3', width: 5 }] }
            });
            entry.map.addChild(routeFeature);
            entry.objects.push(routeFeature);
        }

        if (state.user) {
            const userMarker = new YMapMarker({
                coordinates: [state.user[1], state.user[0]]
            }, (element) => {
                const div = document.createElement('div');
                div.style.cssText = 'position:absolute;left:-8px;top:-8px;width:16px;height:16px;box-sizing:border-box;border:1.3px solid #fff;border-radius:50%;background:#007aff';
                element.appendChild(div);
                return element;
            });
            entry.map.addChild(userMarker);
            entry.objects.push(userMarker);
        }

        if (state.destination) {
            const destMarker = new YMapMarker({
                coordinates: [state.destination[1], state.destination[0]]
            }, (element) => {
                const div = document.createElement('div');
                div.style.cssText = 'position:absolute;left:-8px;top:-8px;width:16px;height:16px;box-sizing:border-box;border:1px solid #fff;border-radius:50%;background:#2e7d32';
                element.appendChild(div);
                return element;
            });
            entry.map.addChild(destMarker);
            entry.objects.push(destMarker);
        }

        if (state.navigation) {
            const navMarker = new YMapMarker({
                coordinates: [state.navigation[1], state.navigation[0]]
            }, (element) => {
                const svg = document.createElementNS('http://www.w3.org/2000/svg', 'svg');
                svg.setAttribute('viewBox', '0 0 80 80');
                svg.style.cssText = `position:absolute;left:-13.33px;top:-13.33px;width:26.67px;height:26.67px;filter:drop-shadow(0 0.7px 1.3px #44000000);transform:rotate(${state.navigation[2]}deg)`;
                svg.innerHTML = '<path d="M40 4 L62.4 57.6 L40 44.8 L17.6 57.6 Z" fill="#007aff" stroke="#fff" stroke-width="2.5" stroke-linejoin="round"/>';
                element.appendChild(svg);
                return element;
            });
            entry.map.addChild(navMarker);
            entry.objects.push(navMarker);
        }
    }

    window.parkTrackYandexMaps = {
        async create(elementId, onCamera, onZoneTap) {
            const entry = {
                map: null,
                onCamera,
                onZoneTap,
                pendingState: null,
                objects: []
            };
            entries.set(elementId, entry);

            try {
                await ensureApi('ru_RU');

                const {YMap, YMapDefaultSchemeLayer, YMapDefaultFeaturesLayer, YMapListener} = ymaps3;

                const map = new YMap(document.getElementById(elementId), {
                    location: {
                        center: [34.359757, 61.789114],
                        zoom: 14
                    }
                });

                // Theme is now supported natively in scheme layer or map update
                map.addChild(new YMapDefaultSchemeLayer());
                map.addChild(new YMapDefaultFeaturesLayer());

                const listener = new YMapListener({
                    onUpdate: () => emitCamera(entry)
                });
                map.addChild(listener);

                entry.map = map;

                if (entry.pendingState) {
                    render(entry, entry.pendingState);
                }
                emitCamera(entry);
            } catch (error) {
                console.error('Failed to initialize Yandex Maps 3.0', error);
            }
        },

        update(elementId, stateJson) {
            const entry = entries.get(elementId);
            if (entry) render(entry, JSON.parse(stateJson));
        },

        move(elementId, latitude, longitude, zoom) {
            const entry = entries.get(elementId);
            if (entry && entry.map) {
                entry.map.update({
                    location: {
                        center: [longitude, latitude],
                        zoom,
                        duration: 300
                    }
                });
            }
        },

        setZoom(elementId, zoom) {
            const entry = entries.get(elementId);
            if (entry && entry.map) {
                entry.map.update({
                    location: {
                        zoom,
                        duration: 200
                    }
                });
            }
        },

        destroy(elementId) {
            entries.delete(elementId);
        },

        async suggest(text, south, west, north, east) {
            // suggest/geocode in 3.0 require separate modules.
            // For now returning empty list to avoid crashes.
            return JSON.stringify([]);
        }
    };
})();
