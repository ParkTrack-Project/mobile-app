# ParkTrack 2.0.0

## What's new on Android, iOS and Web

- The navigation panel shows congestion along the remaining route beneath the travel time.
- Map controls no longer include a dedicated 2D/3D button. Use the map's tilt gesture or mouse controls where available.
- The redesigned navigation exit dialog keeps guidance active until you confirm.
- Recent searches have a compact clear-history action with confirmation. Search and route loading use previews of the upcoming content.
- Positioning warnings wait for sustained degradation when a usable fix is available.
- Navigation settings let you choose a marker with or without vehicle lighting and control the general traffic layer where supported.
- Navigation recovers from an incorrect stale location reference, preserving a continuous visual state instead of animating a false long-distance transition.
- Route snapping and off-route recalculation use the shared 10/20/30 m policy, with direction-aware matching for overlapping U-turn segments.
- Hold the version label for three seconds to open opt-in diagnostics. Recordings include initial state, interactions, visible messages, layout samples, bookmarks, and anomaly markers.
- Navigation settings are in the General section.

## Android

- The general traffic switch moved from the map to Navigation settings and retains your existing preference.
- Android route startup reconciles a moving origin with the latest trusted position and keeps Wi-Fi positioning guidance actionable.
- In the light theme, Android uses black status and system navigation bars during guidance.
- Location recovery uses independent network fixes and detects inconsistent timestamps shared by GPS and Fused.

## Web

- The general traffic switch is available in deployments configured for the licensed traffic layer.
