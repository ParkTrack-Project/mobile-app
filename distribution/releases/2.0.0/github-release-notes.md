# ParkTrack 2.0.0

ParkTrack now lets you compare routes, change parking during guidance, and see more of the next maneuver and the road ahead.

## What's new

- Preview and compare alternate routes before departure, switch routes during guidance, or select a different parking area without ending the trip. The route chooser flags known toll roads, ferries and unpaved sections where route data is available.
- Updated the destination card, parking results, parking details and route preview. Find parking or build a route directly from the destination card, and see the expected arrival time and the walk from parking when available.
- See the next street and lane recommendations when the route includes them. The traffic strip shows congestion along the remaining route and uses brighter colors in the light theme.
- The following camera adapts its zoom and tilt to movement and upcoming turns. Tilt the map with a gesture or supported mouse controls.
- The navigation marker banks through curves, lifts off when guidance begins and lands when it ends. Lighting includes brake lights, speed-dependent headlights and turn signals that blink 90 times per minute. Navigation settings offer a marker without lighting and control the general traffic layer where supported.
- Recent searches and places are saved locally and can be cleared from the history header. Loading previews show the shape of the upcoming search and parking content.
- Hold the version label for three seconds to open opt-in navigation diagnostics. Recordings include route and location decisions, presentation events, bookmarks and visible errors, and can be exported for replay.

## Fixes and improvements

- Confirm before ending guidance. Pending and failed recalculations keep the active route visible, and late responses cannot replace a newer route. Trip progress is retained when the route changes.
- Improved marker and camera animation, route trimming and maneuver arrows. Matching and rerouting use the 10/20/30 m policy and account for travel direction on overlapping U-turns.
- Added clearer, retryable route errors and fewer location warnings during brief interruptions. Navigation settings are in General.
- Parking history uses recorded observations for the selected time. The app distinguishes observed occupancy from forecasts when the data is available.

## Android

- The release uses Google Play services Fused Location on Android, including during guidance. It validates measurements and uses the reported speed and direction when available. Diagnostics can still record raw provider measurements.
- MapKit supplies route alternatives and lane metadata where available. Turn signals can use the next matched maneuver when intersection topology is unavailable.
- During guidance in the light theme, Android uses black status and system navigation bars. The general traffic preference is available in Navigation settings.

## Web

- OSRM routes can supply next-street and lane information, and turn signals can account for earlier eligible turns when intersection data is complete.
- Improved WebGL marker movement and camera handoffs, including recovery after a tab resumes. The general traffic layer is available on deployments configured for licensed access.
- Restored the map provider's built-in attribution and controls.
