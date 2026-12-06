# ParkTrack 1.5.0 validation

Version `1.5.0+8` is based on the procedural marker from `feature/custom-navigation-marker` at `36aebf9`.

## Renderer

The material atlas in `529bf93` used a reflection band across the roof and a rising rim highlight. The later renderer used broad interpolation towards the emission color, which reduced this tonal variation. The current material restores the reflection band and rim shading with a view-dependent satin highlight. Internal light adds tinted transmission to the shaded surface.

The startup timeline is evaluated from the first presented Android texture frame or the first on-screen Web render. Android prepares its mesh and shaders when the map initializes. Flutter coalesces position and heading notifications from the same frame. The Web marker requests map redraws at the absolute lighting boundaries and while the rear lights are ramping. A test checks the seven phase boundaries and the shared binary export.

The destination pin has a single vector source. Android uses the antialiased 4× raster version and Web uses the vector directly. Both anchor the tip at the geographic position.

## Verification

- Flutter 3.41.7. Source generation, static analysis, and 233 Flutter tests passed.
- Nine Node rendering and timing tests and the standalone Java startup tests passed.
- Headless Chrome compiled the production GLSL and rendered 16 light and dark views at different zooms and angles.
- The Web release build completed and bundles the shared vector pin.
- The Play workflow's local Android release build produced an app bundle.
- The dependency versions are unchanged. The updated transitive Shelf checksum matches the published 1.4.3 package.

## Android profile observations

Profile builds used a Pixel 7 emulator with Android 13, SwiftShader, a 720×1600 viewport, and a 60 Hz display setting. The fixed-coordinate harness exercised five navigation sessions in two themes, including two timed camera pans. The SDK drew offline placeholder tiles. The harness calls the native map widget directly, so it does not exercise the production Flutter pose coalescing change.

| Measured metric | Baseline | Initial candidate |
| --- | ---: | ---: |
| Navigation request to first marker buffer queued | 376.05 ms | 17.03 ms |
| Navigation request to first marker buffer latched | 469.10 ms | 686.76 ms |
| Marker EGL swap p95 | 64.18 ms | 162.76 ms |
| Marker buffer dequeue p95 | 6.69 ms | 114.34 ms |
| Android compositor frame p95 | 147.20 ms | 401.35 ms |
| Android janky frames | 83/120 | 77/83 |
| Marker producer CPU time across all sessions | 1.10 s | 1.11 s |

Concurrent host build work affected the candidate run. Flutter build durations were at most 2.88 ms in the baseline and 2.38 ms in the candidate. The emulator reproduced buffer and compositor delays. It did not establish 60 Hz performance. Candidate session peak RSS ranged from 234.68 to 241.21 MiB without a monotonic increase across the five sessions. This short run does not establish long-term memory stability.

## Before publication

Exercise navigation with live tiles on a physical 60 Hz device. Confirm the lighting transitions while panning, repeat navigation sessions, and check frame timing and memory with a longer run. Use the local signed release artifact for the store pre-launch check and review the localized release notes before submitting the release.
