# ParkTrack 2.0.0 development status

## Navigation field-test build

The optimized Android ARM64 APK and Web build were compiled from application
commit `1c0af45` with the diagnostics flag. The signed APK installed and
launched on a read-only Android emulator in 1.30 seconds. The APK SHA-256 is
`a1ae7c32759e8f805097e36742dd4b7c0da755e54eb3ecc99c5ace7bf0631684`.
The common positioning, routing,
presentation and settings changes are in `release/2.0.0` at `6264ef5`.
The field-build instructions cover on-device recording and offline analysis.
[Diagnostics and replay](navigation-diagnostics.md)

| Check | Observed result |
|---|---|
| Same synthetic input before and after | Accepted cadence rose from 0.39 Hz to 2.10 Hz. The longest gap fell from 30.42 s to 1.10 s. Nine false zero-speed updates became three unavailable readings and zero false zeros. |
| Optimized Chrome with simulated coordinates and a recorded route response | Fifteen moving fixes delivered and accepted at 2.31 Hz, with a 0.44 s longest accepted gap during that segment. The speed badge showed 13 km/h and confirmed route progress advanced from 1.7 m to 25.1 m. Guidance ran with no uncaught browser exception. Across the mixed test window, 10 of 605 Flutter frames took more than 16.7 ms to build or raster. |
| Chrome diagnostic ZIP | Recorded through Settings, route selection and guidance. The app exported the archive. The analyzer and production pipeline replay both processed it locally. The recorder tests verified schema, redaction, decimation and recovery of complete lines. |
| Web marker elevation | The production WebGL overlay over a real Yandex basemap visibly lifted and lowered both marker variants at 0° and 20° tilt. The ground reference stayed fixed. All four landing transitions ran without renderer errors. |
| Chrome recording overhead | Four 12-second guided-motion windows on the optimized `ab6e5a5` build alternated recording off, on, on, off. Chrome renderer task time was 4.46–4.55 s with recording off and 4.35–4.42 s with recording on. The sample is too small to estimate an overhead margin or infer Android CPU and battery use. |
| Automated and build checks | Integration analysis passed. 310 Flutter tests and 34 Node tests passed. The production replay regressions include a temporary provider outage, failed and successful timed reroutes, and speed estimation from 5 to 25 km/h and at 80 km/h. The release baseline passed 32 targeted tests. The generated Android marker check and both optimized builds passed. |

Android requests explicit network and fallback measurements every 400 ms, subject
to provider delivery. The fallback stream stays subscribed, network preference
expires after a short freshness window, and a rejected jump no longer disables
later plausible GPS fixes. The Android and browser adapters preserve missing
speed as unavailable. The shared movement estimate drives guidance and visual
features. Fresh confirmed arrivals clear route selection and return to the
destination card. Browser geolocation offers no provider-selection or cadence
control.

The routing fixes cover malformed geometry, provider failures and late
responses, and preserve the active route on failed recalculation. The
navigation screen uses a common presentation position for the marker, camera
follow and route head, with confirmed progress for maneuvers and arrival.
The final UI includes the Navigation settings page, a traffic progress arrow,
search distances, the inverted dark destination pin, corrected loading states,
long-press place copying, branded Yandex launch alerts and payment confirmations
when supported by the route or parking data.

MapKit supplies route alternatives, toll flags and usable lane recommendations
when available. OSRM supplies candidate routes and explicit lane metadata on
covered roads. The current integration has no verified toll price or legal
speed-limit source. The parking response exposes a ruble-per-hour price and
has no separate paid flag for an unknown tariff. [Speed limit data](speed-limit.md)

The physical Android trip still needs measurements of provider cadence and
accuracy under interference, route and camera continuity, brake and turn
lighting, marker roll and elevation at normal and top-down angles, and
recording overhead against the same trip with recording off. Native sharing
and file-picker export still need a device check. The browser and synthetic
scenarios measure the inputs delivered to the app and its responses. Web
diagnostics capture sampled poses and camera state. The independent route-head
offset is available on Android. Frame events measure Flutter build and raster
work. The native and WebGL map renderers have their own presentation timing.

Feature branches already checked out in other worktrees were left in place.
The synchronized local `-field` successors carry their corrections or
capability review. The diagnostics, brake lights, body roll, takeoff and
landing, place card and alternative-route selection branches were advanced
directly. No feature from this integration was merged into `main`.

## Earlier release and review status

`release/2.0.0` retains version `2.0.0+9` and the finalized ParkTrack 1.5.0 baseline. The approved exit confirmation and release refinements are included. The refined place card, alternative-route selection, and existing takeoff and landing experiment are available in `integration/2.0.0` for manual testing.

## Release baseline

| Area | Behavior | Commits |
|---|---|---|
| Location | Browsing, centering, parking, routing, and navigation consume the same accepted stream. Android checks the actual provider and prioritizes `LocationManager.NETWORK_PROVIDER` even with coarse accuracy. The dedicated `GPS_PROVIDER` stream is a fallback without a Google Play Services dependency. Browser geolocation requests medium accuracy and retains browser simulation. | `35025cd`, `b87ae7b`, `9e01b54` |
| Routing | Navigation reuses the preview. Pending, failed, and obsolete recalculations preserve the active route. The instruction card stays visible. Initial failures distinguish timeout, network, no drivable road, malformed data, and provider failures, with retry using a newly accepted origin. | `35025cd`, `b87ae7b` |
| Movement | Accepted fixes and confirmed guidance remain separate from marker and camera animation. Fix timing, route distance, the local tangent, and bounded prediction drive visual movement. The animated route head uses the visual cursor and retains traffic styling while the rest of the line and maneuver geometry are reused. Manual gestures suspend camera follow. | `03d097c` |
| Recommendations | A centralized policy presents one warning, with persistence thresholds, stable recovery, and per-condition dismissal. | `d39c436`, `2021489` |
| Navigation settings | The existing general traffic preference moved into Settings. The switch updates the existing map and is disabled in unlicensed Web configurations. Route congestion, traffic-aware ETA, and the remaining-route strip use independent route data. The marker preference defaults to With lights. | `d39c436`, `2021489` |
| Search history | Queries use a history icon, places retain a place icon, and the section header has a localized trash action with confirmation. The 30-entry limit, deduplication, ordering, storage, and individual removal remain. | `609a149`, `9e01b54`, `d39c436` |
| Loading | Static, themed placeholders cover place results, parking results, route construction and the account row while authentication resolves. Parking details retain their content-specific skeleton. Place details already render from selected data. The other settings rows render immediately. Compact form submission, map initialization and navigation-start indicators remain appropriate for indeterminate operations. | `d39c436` |
| Exit confirmation | The manual review approved the existing dialog, including its Continue and Finish actions. The feature merge contains only its overlay and localization changes. | `d50a859`, `84028fe` |

### Positioning findings

The warning previously treated the five-second network fallback deadline and each accepted non-network fix as signs of network failure. It also showed low accuracy on the first reading above 50 m, even when the fix remained usable, and showed startup loss after an independent timer. Wi-Fi was queried separately, but the enabled/disabled status could take precedence over the underlying location condition. The guidance card could independently report signal loss.

The presentation policy now distinguishes adapter enabled state and Wi-Fi connectivity on Android, network provider availability, network silence, accepted fix freshness, and suspicious fallback. A usable accurate fix suppresses provider-only warnings. The startup grace for a missing browsing fix is 18 seconds. Low accuracy becomes eligible during location-dependent work after 25 seconds, with 60 m entry and 40 m recovery thresholds. Material network degradation becomes eligible after 30 seconds. Loss of usable guidance and suspicious measurements affecting navigation are eligible immediately. Warning state requires eight seconds of stable recovery, and dismissal lasts five minutes per condition. A higher-priority condition can appear during that cooldown. Network-first arbitration and GPS quarantine use the existing checks.

The previous Android network path rejected fixes above 50 meters. When it fell back, the fused request used high accuracy with a two-second requested interval and could accept a conflicting measurement without a plausibility check against the last trusted location. Navigation used the shared stream and separately rejected fixes above its threshold. MapKit's user location layer was already disabled.

The arbiter checks coordinate validity, accuracy metadata and timestamp, compares displacement with elapsed time and the fixes' uncertainty, and retains a trusted network preference across short gaps. A suspicious Android fallback stays quarantined until a plausible independent network fix is accepted. Coarse accepted positions remain usable. Navigation limits progress, prediction, arrival, and deviation confirmation according to uncertainty. When fresh accepted fixes stop, the last location is marked degraded. Android requests both providers at 500 ms when subscribed, with zero minimum distance. The network request was already 500 ms before this release.

Browser geolocation exposes neither the underlying provider nor a reliable Wi-Fi enabled flag. Medium accuracy expresses a browser preference. It cannot identify a network-only measurement. Without independent observations, a stable spoofed position at startup or a sufficiently gradual drift may resemble plausible movement. [Android LocationManager](https://developer.android.com/reference/android/location/LocationManager) · [MDN Geolocation](https://developer.mozilla.org/en-US/docs/Web/API/Geolocation)

### Routing findings

- The instruction card mapped the off-route flag to the generic construction error even when no routing request had failed. Startup could trigger a recalculation immediately from a single outside-route match.
- Initial parking routing could lose usable results when the native geometry request failed before the backend was tried. A non-null but too-short polyline could also shadow the fallback geometry after it completed. A missing or malformed route now has a separate failure path.
- Destination construction and navigation startup previously shared the generic error for missing geometry, provider and SDK exceptions, network failure, and timeouts. Native MapKit response errors now retain their category. The Web router distinguishes OSRM no-road responses from malformed geometry and transport failures.
- The initial preview, route backend and recalculation use bounded request times. Recalculation is serialized and checks session and location revisions before applying a result. Retry is subject to a time and movement gate. Traffic enrichment is independent of route success. Development diagnostics include operation, accepted source, accuracy, age and error category without raw coordinates or keys.

## Manual review and integration

| Branch after `feature/2.0.0/` | Decision and changes | Implementation |
|---|---|---|
| `place-card-redesign` | Integration only. Parking is the primary action, in-app routing is secondary, and the external Yandex action has a text label. The title uses up to three lines with adaptive sizing, the optional address uses up to two, and the neutral press highlight and copy feedback preserve the full original name. The desktop Web action opens the available Yandex Maps website. | `a61d27e`, `550c219` |
| `route-preview-redesign` | Rejected. Reverted in integration. The local branch was deleted after verifying its tip `e22b74a` remains reachable from integration history. | `9c1dacf` |
| `parking-card-redesign` | Rejected. The original details card is restored. The experimental branch remains in local history. | `f7a7ab5` |
| `parking-search-card-redesign` | Rejected. The original result rows are restored, with the release loading-state improvement applied. The experimental branch remains in local history. | `c5f2425` |
| `alternative-route-selection` | Integration only. Independent branch created from release. Cards and map selection share one candidate, with stable drawing order and traffic gradients and maneuver arrows for the selected route when available. | `058d564`, `68e706e` |
| `takeoff-landing` | Integration only. The illuminated variant retains the 3,532 ms lighting boundary, 650 ms takeoff, and 600 ms descent plus rear-light fade. The unlit variant uses a separate takeoff clock and finishes at touchdown. Geometry, shadows, roll and camera behavior remain. | `3c1d4f9`, `f6db5ec`, `3f28fa3` |

Android and Web use the same procedural marker renderer for both lighting variants. The lights-off policy skips the lighting sequence and lamp passes while retaining the emerald body and ground shadow. Settings uses two cached renders of that geometry. iOS uses lit and unlit variants of the existing generated MapKit model, with matching body geometry and separate baked shadow and lighting assets.

The active alternatives panel requests from a fresh accepted position to the existing destination. Current guidance keeps running while a candidate is selected. Closing the panel restores its presentation. Confirmation checks fix freshness, distance to the candidate, progress from its departure and moving course. A stale candidate is refreshed for another confirmation. Committing a valid option updates the route, maneuvers, traffic strip and ETA within the existing session. Manual requests are bounded and serialized against automatic rerouting; an obsolete response cannot commit a route.

### Provider capabilities

- Android and iOS MapKit request up to three driving routes and use provider order for the recommendation. The bridge includes MapKit traffic edges and confirmed toll, ferry, and unpaved-road flags. [MapKit driving options](https://yandex.com/maps-api/docs/mapkit/com/yandex/mapkit/directions/driving/DrivingOptions.html) · [MapKit route flags](https://yandex.com/maps-api/docs/mapkit/com/yandex/mapkit/directions/driving/Flags.html)
- Web consumes valid alternatives returned by the configured Yandex v3 interface. The API exposes a response array but offers no documented route-count option. The current OSRM fallback requests up to three alternatives and exposes geometry, steps, duration and distance. OSRM does not supply live congestion in this deployment. The existing optional v2.1 traffic path remains disabled by default and continues to use its single-route API when enabled. The v2.1 MultiRoute API is documented but would need testing with a licensed deployment before enabling it. [Yandex v3 API reference](https://yandex.com/maps-api/docs/js-api/ref/index.html) · [OSRM Route Service](https://project-osrm.org/docs/v5.24.0/api/#route-service) · [Yandex v2.1 MultiRoute](https://yandex.com/dev/jsapi-v2-1/doc/en/v2-1/dg/concepts/router/multiRouter)

### Manual review validation

- Static analysis and the full 301-test Flutter run passed, including the narrow route-card layout in both themes. All 34 Node tests, the generated Android marker resource check, and the standalone Java flight test passed. The production JavaScript Web build and ARM64 Android debug APK built successfully. The initial Android package attempt ran out of disk space. The ARM64 retry succeeded after clearing generated build intermediates.
- Chrome rendered the real Yandex basemap with synthetic authentication and browser positioning. A recorded OSRM response displayed one 1.2 km route with a provider duration of 104 seconds. A second provider response supplied two routes. The browser displayed both, started guidance, opened alternatives during guidance, and confirmed the other route at a simulated stationary position. The maneuver changed from a right turn in 1 km to a left turn in 30 m. The scripted browser run observed two routing responses and no uncaught exceptions.
- The Android APK installed and opened the login screen on the emulator. The emulator displayed a System UI responsiveness dialog, which limited further Android UI checks. Physical-device route switching while moving, positioning under real interference, licensed Web traffic, iOS rendering, mobile assistive technology and controlled performance measurements remain manual checks.
- Local Chrome captures are in `.artifacts/parktrack-review-settings-light.png`, `.artifacts/parktrack-review-alternatives-web.png`, `.artifacts/parktrack-review-active-options-web.png`, `.artifacts/parktrack-review-route-switched-web.png`, `.artifacts/parktrack-review-navigation-dark.png` and `.artifacts/parktrack-review-exit-dialog-web.png`.

## Previous validation before the manual review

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
