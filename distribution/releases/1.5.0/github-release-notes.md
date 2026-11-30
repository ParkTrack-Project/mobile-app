# ParkTrack 1.5.0

ParkTrack 1.5.0 updates in-app driving navigation on Android and Web/PWA.

## What's new

- The location arrow moves smoothly. Before driving, the map uses the device compass when available. During the trip, it follows the direction of travel and remembers it at stops.
- Use **My location** to return to the route or switch between heading-up and north-up views. The map resumes following seven seconds after manual interaction.
- The completed part of the route disappears. The upcoming turn is marked on the route and in the maneuver card. Traffic colors appear on segments with traffic data.
- Speed has its own indicator at the top. The bottom panel shows the remaining time, distance, and estimated arrival time. Switch the theme from the navigation screen.

## Fixes and improvements

- Navigation snaps the location arrow to the route when nearby and starts rebuilding the route when the driver is more than 60 m away.
- Android keeps network-first positioning with GPS fallback and shows a short reminder when Wi-Fi is off.
- When a route provider supplies no segment-level traffic data, the route appears in a neutral color.
