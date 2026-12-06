# ParkTrack 2.0.0 development status

The version-only release baseline is `e8d4a79` (`2.0.0+9`). Its parent is the final 1.5.0 commit, `e92505b`, based on `feature/custom-navigation-marker`. Each feature branch starts directly from the same 2.0.0 baseline. Development merges are on `integration/2.0.0`.

| Feature | Branch after `feature/2.0.0/` | Status and independent checks | Dependencies and limitations |
|---|---|---|---|
| Next street | `next-street` | Integrated, `7b72ffb`. 15 focused Flutter tests, 10 Node tests, analysis and Android SDK compilation passed. | MapKit annotations and existing Web OSRM steps. Hidden for unavailable or conflicting data. |
| Maneuver turn signals | `turn-signals` | Integrated, `3c57449`. 21 focused Flutter tests, 11 Node tests and analysis passed. | Existing Web OSRM only. Suppresses signals before earlier legal same-side turns and when topology, course, or maneuver data is unreliable. |
| Brake lights | `brake-lights` | Integrated, `c1509a8`. Two controller tests, 10 Node tests and analysis passed. | Requires reliable position and speed accuracy. Startup and landing override braking. |
| Takeoff and landing | `takeoff-landing` | Integrated, `a5385e1`. Java and Node flight clocks, Android marker SDK compilation and bridge tests passed. | Navigation ends immediately. The cosmetic marker handoff can finish while the map stays open. |
| Body roll | `body-roll` | Integrated, `d9e8789`. Nine Flutter tests, 10 Node tests, Java clocks and Android marker SDK compilation passed. | Requires a confirmed moving course on a matched curve. Limited to six degrees. |
| Adaptive zoom | `adaptive-zoom` | Integrated, `6d558f0`. 31 focused Flutter tests and analysis passed. | Uses fix speed, maneuver context and viewport. Road class is unavailable. |
| Smooth movement | `smooth-movement` | Integrated, `ff50e6f`. 25 Flutter tests, 11 Node tests and analysis passed. | Corrects only visual pose. Uses the existing bounded forecast. |
| Dynamic headlight | `dynamic-headlight` | Integrated, `7452f10`. Two controller tests, nine Node tests and analysis passed. | Returns to neutral when speed expires. The startup and landing states own light activation. |
| Adaptive tilt | `adaptive-tilt` | Integrated, `46972bf`. 25 Flutter tests, nine Node tests and analysis passed. | Session-level 3D opt-in. Starts in 2D and respects manual gestures and orientation. |
| Route traffic bar | `route-traffic-bar` | Integrated, `309780d`. Nine focused Flutter tests and analysis passed. | Aligned congestion levels only. Unknown sections are neutral. MapKit severe congestion is brown on the strip. |
| Speed limit | `speed-limit` | Capability review, `8ef7acd`. Display disabled. | MapKit's raw edge limits have no documented unit or unknown sentinel. Existing Web data does not supply verified legal limits. The feature branch includes `docs/2.0.0/speed-limit.md`. |
| Lane guidance | `lane-guidance` | Integrated, `289a8dc`. 16 Flutter tests, 10 Node tests, analysis and Android SDK compilation passed. | Uses annotated MapKit signs or explicit OSRM lane data. Hidden when support is absent. |

## Combined validation

The integration animator gives termination and startup precedence over maneuver signals and brake lights. Headlight reach changes the ground geometry independently. Takeoff and landing adjust elevation and shadow. Body roll changes the attached geometry and lamps. Adaptive tilt and zoom share the camera-follow command.

The combined checkout passed 264 Flutter tests, 19 Node tests and full static analysis. The Web production build completed. The Java marker classes compiled against Android SDK 36 and the pinned MapKit 4.19.0 library. The standalone Android startup, flight, and roll tests passed. Live Android replay, a long-running memory check, and refresh-rate validation remain outstanding. ADB could not open its local listener under the managed session.

Brake-light calibration starts at −1.2 m/s², waits at least 300 ms, and uses a −0.6 m/s² release threshold. The renderer applies a 220 ms brightness transition. Headlight reach uses the five speed anchors in `HeadlightReach.targets` and a 320 ms geometry transition. Both reset on stale input. The traffic strip uses cached geographic-distance runs and preserves the existing map-line colors.

## 1.5.0 profile follow-up

A quieter rerun on the same 60 Hz Pixel 7 emulator reduced request-to-first-marker-buffer queue latency from 376.05 to 144.07 ms. Android gfxinfo frame p95 moved from 150 to 121 ms, while jank moved from 83/120 to 100/136 frames. Warm stationary frame p95 went from 90.38/66.33 to 88.78/73.50 ms. The two camera-pan windows moved from 156.20/146.12 to 123.17/146.89 ms. Five quiet candidate session peak RSS values fell between 232.68 and 234.04 MiB. The software-rendered emulator and offline tiles do not establish the 16.7 ms target or long-term memory stability. See the [release validation](../release-1.5.0-validation.md) for the initial profile run.

The exact 1.5.0 commit built for Web and produced a signed Android App Bundle in 79.5 seconds. `jarsigner -verify` passed. The bundle SHA-256 is `40b2c3cb3803cfc64a3fdbd678241ea9fc86a139c2e8737e0e70372ea4e07341`. Complete the physical-device profile and store pre-launch checks before submitting.
