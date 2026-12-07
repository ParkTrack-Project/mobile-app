# ParkTrack 2.0.0 development status

`release/2.0.0` includes the finalized ParkTrack 1.5.0 baseline from `main` and retains version `2.0.0+9`. The previously approved remaining-route traffic bar is present in both branches. The navigation reliability, movement, traffic control, and history changes below are approved for the release baseline. The individual redesigns and the corrected takeoff and landing are available in `integration/2.0.0` for manual approval.

## Release baseline

| Area | Behavior | Commits |
|---|---|---|
| Location | Browsing, centering, parking, routing, and navigation consume the same accepted stream. Android checks the actual provider and prioritizes `LocationManager.NETWORK_PROVIDER` even with coarse accuracy. The dedicated `GPS_PROVIDER` stream is a fallback without a Google Play Services dependency. Browser geolocation requests medium accuracy and retains browser simulation. | `35025cd`, `b87ae7b`, `9e01b54` |
| Routing | Navigation reuses the preview. Pending, failed, and obsolete recalculations preserve the active route. The instruction card stays visible. Initial failures distinguish timeout, network, no drivable road, malformed data, and provider failures, with retry using a newly accepted origin. | `35025cd`, `b87ae7b` |
| Movement | Accepted fixes and confirmed guidance remain separate from marker and camera animation. Fix timing, route distance, the local tangent, and bounded prediction drive visual movement. The animated route head uses the visual cursor and retains traffic styling while the rest of the line and maneuver geometry are reused. Manual gestures suspend camera follow. | `03d097c` |
| Recommendations | Both map modes show localized, dismissible positioning status. A dismissal has a three-minute cooldown. Android can check Wi-Fi and offer system settings. Browser warnings use the browser fix and permission state. | `35025cd`, `9e01b54` |
| Traffic | Android's general MapKit traffic switch remembers its setting. Route congestion and the remaining-route traffic bar use separate data. The deployed Web configuration has general traffic disabled because it requires licensed support. | `35025cd` |
| Search history | Up to 30 recent submitted queries and selected places. Entries are deduplicated, can be removed individually, and persist locally. Places preserve available addresses and coordinates. | `609a149`, `9e01b54` |

### Positioning findings

The previous Android network path rejected fixes above 50 meters. When it fell back, the fused request used high accuracy with a two-second requested interval and could accept a conflicting measurement without a plausibility check against the last trusted location. Navigation used the shared stream and separately rejected fixes above its threshold. MapKit's user location layer was already disabled.

The arbiter checks coordinate validity, accuracy metadata and timestamp, compares displacement with elapsed time and the fixes' uncertainty, and retains a trusted network preference across short gaps. A suspicious Android fallback stays quarantined until a plausible independent network fix is accepted. Coarse accepted positions remain usable. Navigation limits progress, prediction, arrival, and deviation confirmation according to uncertainty. When fresh accepted fixes stop, the last location is marked degraded. Android requests both providers at 500 ms when subscribed, with zero minimum distance. The network request was already 500 ms before this release.

Browser geolocation exposes neither the underlying provider nor a reliable Wi-Fi enabled flag. Medium accuracy expresses a browser preference. It cannot identify a network-only measurement. Without independent observations, a stable spoofed position at startup or a sufficiently gradual drift may resemble plausible movement. [Android LocationManager](https://developer.android.com/reference/android/location/LocationManager) · [MDN Geolocation](https://developer.mozilla.org/en-US/docs/Web/API/Geolocation)

### Routing findings

- The instruction card mapped the off-route flag to the generic construction error even when no routing request had failed. Startup could trigger a recalculation immediately from a single outside-route match.
- Initial parking routing could lose usable results when the native geometry request failed before the backend was tried. A non-null but too-short polyline could also shadow the fallback geometry after it completed. A missing or malformed route now has a separate failure path.
- Destination construction and navigation startup previously shared the generic error for missing geometry, provider and SDK exceptions, network failure, and timeouts. Native MapKit response errors now retain their category. The Web router distinguishes OSRM no-road responses from malformed geometry and transport failures.
- The initial preview, route backend and recalculation use bounded request times. Recalculation is serialized and checks session and location revisions before applying a result. Retry is subject to a time and movement gate. Traffic enrichment is independent of route success. Development diagnostics include operation, accepted source, accuracy, age and error category without raw coordinates or keys.

## Integration-only changes in this update

| Branch after `feature/2.0.0/` | Changes | Implementation |
|---|---|---|
| `place-card-redesign` | Place name and address lead the card. Route construction says “Route”. Long-press and a dedicated copy control copy the complete title. | `dc6dcf6` |
| `route-preview-redesign` | Travel time, distance and ETA are grouped above a dedicated navigation-start action. | `c6f9e2a` |
| `navigation-exit-dialog` | Branded confirmation uses Continue and Finish. Guidance stays active until confirmation. | `d50a859` |
| `parking-card-redesign` | Availability and price appear first. Capacity, restrictions, timestamps, forecast and existing actions remain available. | `795a1b3` |
| `parking-search-card-redesign` | Consistent row layout across platforms with prominent availability, compact facts and accessible route controls. | `68a9183` |
| `takeoff-landing` | Shared elevation, body scale, shadow and projected lighting respond to flight progress. The top-down body scales from 0.91 to 1.00. The original 3,532 ms lighting boundary and 650 ms takeoff and 600 ms landing are preserved. | `3c1d4f9` |

The release update and all six branch tips are included in the combined integration at `b25c469`. Existing experimental features remain integrated. The release includes the approved parts of smooth movement and excludes the six branch redesigns and flight correction.

## Validation on December 7, 2026

- The combined code passed 289 Flutter tests, 31 Node tests, static analysis, the Android marker resource check, and the standalone Java flight test. Web JavaScript production and Android debug builds succeeded. The Web build reported the existing WebAssembly compatibility warnings from secure storage.
- A controlled Android emulator probe used the real app Kotlin provider bridge and Flutter arbiter. The network provider was enabled but returned no usable fix. After the fallback grace period, verified GPS fixes arrived with 999–1,136 ms between samples and 1–18 ms measurement age in the captured moving segment. An injected jump of approximately 5.3 km was rejected despite reporting 5 m accuracy. Subsequent GPS readings stayed quarantined when the network provider still supplied no fix. This measured Android fallback delivery in an emulator. Comparable before-and-after field cadence and actual network provider cadence are unavailable.
- Chrome ran the compiled app with synthetic authentication and a place suggestion fixture. Browser geolocation supplied a simulated 160 m fix. Search displayed separate query and place history. After the query was deleted and the app reloaded, the place and its address remained in history. A live browser OSRM route request returned 36 vertices. The Yandex base map failed to load from the local origin, so live route overlays, camera follow, and the in-app termination and parking flows remain pending in a supported deployment.
- Chrome WebGL rendered the procedural marker at 0°, 15°, 30°, 45°, and 60°, plus a representative 20° adaptive view. The contact sheet covers light and dark backgrounds, multiple bearings, and zooms 16 and 18. Grounded, mid-flight, and hovering frames rendered without WebGL errors, with a visible size and shadow change from directly above. Local captures are in `.artifacts/parktrack-2.0-flight-chrome.png` and `.artifacts/parktrack-2.0-history-web.png`.
- Still pending are real Android testing under jamming or spoofing, comparison to a known position and Yandex Navigator, live Android takeoff and landing on the map, Safari/iOS validation, and a controlled before-and-after run for camera synchronization, frame timing, CPU and memory. Emulator replay and WebGL screenshots do not establish field spoofing resistance or end-to-end frame performance.

## Earlier experimental development

The results below refer to the original feature development. Entries other than the route traffic bar and the approved movement work still await manual approval.

| Feature | Branch after `feature/2.0.0/` | Status and independent checks | Dependencies and limitations |
|---|---|---|---|
| Next street | `next-street` | Integrated, `7b72ffb`. 15 focused Flutter tests, 10 Node tests, analysis and Android SDK compilation passed. | MapKit annotations and existing Web OSRM steps. Hidden for unavailable or conflicting data. |
| Maneuver turn signals | `turn-signals` | Integrated, `3c57449`. 21 focused Flutter tests, 11 Node tests and analysis passed. | Existing Web OSRM only. Suppresses signals before earlier legal same-side turns and when topology, course, or maneuver data is unreliable. |
| Brake lights | `brake-lights` | Integrated, `c1509a8`. Two controller tests, 10 Node tests and analysis passed. | Requires reliable position and speed accuracy. Startup and landing override braking. |
| Takeoff and landing | `takeoff-landing` | Integrated, `a5385e1`. Java and Node flight clocks, Android marker SDK compilation and bridge tests passed. | Navigation ends immediately. The cosmetic marker handoff can finish while the map stays open. |
| Body roll | `body-roll` | Integrated, `d9e8789`. Nine Flutter tests, 10 Node tests, Java clocks and Android marker SDK compilation passed. | Requires a confirmed moving course on a matched curve. Limited to six degrees. |
| Adaptive zoom | `adaptive-zoom` | Integrated, `6d558f0`. 31 focused Flutter tests and analysis passed. | Uses fix speed, maneuver context and viewport. Road class is unavailable. |
| Smooth movement | `smooth-movement` | Initial experiment integrated via `ff50e6f`. Approved movement work is present in release via `03d097c`. | Corrects only visual pose. Uses the existing bounded forecast. |
| Dynamic headlight | `dynamic-headlight` | Integrated, `7452f10`. Two controller tests, nine Node tests and analysis passed. | Returns to neutral when speed expires. The startup and landing states own light activation. |
| Adaptive tilt | `adaptive-tilt` | Integrated, pending manual testing. | Runs during camera follow. Manual gestures pause follow and heading-up and north-up remain available. |
| Route traffic bar | `route-traffic-bar` | Manually approved. Included in release and integration by `07e5f13`. | Uses aligned route congestion. Unknown sections are neutral. |
| Speed limit | `speed-limit` | Capability review, `8ef7acd`. Display disabled. | MapKit's raw edge limits have no documented unit or unknown sentinel. Existing Web data does not supply verified legal limits. See [the capability review](speed-limit.md). |
| Lane guidance | `lane-guidance` | Integrated, `289a8dc`. 16 Flutter tests, 10 Node tests, analysis and Android SDK compilation passed. | Uses annotated MapKit signs or explicit OSRM lane data. Hidden when support is absent. |

## Earlier combined validation

The integration animator gives termination and startup precedence over maneuver signals and brake lights. Headlight reach changes the ground geometry independently. Takeoff and landing adjust elevation and shadow. Body roll changes the attached geometry and lamps. Adaptive tilt and zoom share the camera-follow command.

The combined checkout passed 264 Flutter tests, 19 Node tests and full static analysis. The Web production build completed. The Java marker classes compiled against Android SDK 36 and the pinned MapKit 4.19.0 library. The standalone Android startup, flight, and roll tests passed. Live Android replay, a long-running memory check, and refresh-rate validation remain outstanding. ADB could not open its local listener under the managed session.

Brake-light calibration starts at −1.2 m/s², waits at least 300 ms, and uses a −0.6 m/s² release threshold. The renderer applies a 220 ms brightness transition. Headlight reach uses the five speed anchors in `HeadlightReach.targets` and a 320 ms geometry transition. Both reset on stale input. The traffic strip uses cached geographic-distance runs and preserves the existing map-line colors.

## 1.5.0 profile follow-up

A quieter rerun on the same 60 Hz Pixel 7 emulator reduced request-to-first-marker-buffer queue latency from 376.05 to 144.07 ms. Android gfxinfo frame p95 moved from 150 to 121 ms, while jank moved from 83/120 to 100/136 frames. Warm stationary frame p95 went from 90.38/66.33 to 88.78/73.50 ms. The two camera-pan windows moved from 156.20/146.12 to 123.17/146.89 ms. Five quiet candidate session peak RSS values fell between 232.68 and 234.04 MiB. The software-rendered emulator and offline tiles do not establish the 16.7 ms target or long-term memory stability. See the [release validation](../release-1.5.0-validation.md) for the initial profile run.

The exact 1.5.0 commit built for Web and produced a signed Android App Bundle in 79.5 seconds. `jarsigner -verify` passed. The bundle SHA-256 is `40b2c3cb3803cfc64a3fdbd678241ea9fc86a139c2e8737e0e70372ea4e07341`. Complete the physical-device profile and store pre-launch checks before submitting.
