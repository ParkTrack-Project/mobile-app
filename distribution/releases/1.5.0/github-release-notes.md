# ParkTrack 1.5.0

ParkTrack 1.5.0 brings a major navigation update, clearer route previews, and a more responsive map.

## What's new

- A compact emerald 3D marker shows your position and heading during navigation.
- The marker is rendered consistently on Android, iOS, and Web, with refined lighting, visible headlights and rear lamps, and smoother startup animation.
- The location arrow moves smoothly between fixes when the car is moving. At stops, it keeps the last direction of travel.
- Use **My location** to return to the route or switch between heading-up and north-up views. The map resumes following seven seconds after manual interaction.
- The map draws upcoming maneuvers reported by the route provider as solid white arrows with a continuous outline and turn-specific silhouettes. The maneuver card has a larger arrow and distance.
- The bottom panel highlights remaining time and groups distance with estimated arrival. The theme switch appears above **My location** during navigation.
- Route progress is matched to the road, and the remaining route updates as you move. If you stray more than 60 m, navigation starts rebuilding the route.
- Navigation camera updates follow the device heading smoothly. Map gestures temporarily pause following, then it resumes automatically.
- Map controls and parking details stay usable while map data loads; map theme changes apply immediately.

## Fixes and improvements

- Navigation snaps the location arrow to the route when nearby and starts rebuilding the route when the driver is more than 60 m away.
- Traffic appears as a continuous route strip with smooth color transitions and a separate color for the heaviest jams.
- Route previews show traffic by segment when the map provider supplies it, and keep a clear default style when it does not.
- Parking search results are easier to scan and select directly from the map.
- The Web map uses Yandex Maps API 3 with synchronized theme and locale, working map interactions, and improved POI behavior.
- Web routes show maneuver arrows above traffic styling, including legal alternatives and explicit first U-turns when available.
- Network failures preserve cached parking data when recovery is possible.

## Android

- The regular map and active navigation share network-first positioning with GPS fallback and retain the Wi-Fi reminder. In north-up mode, **My location** uses the standard arrow.
- Route previews show traffic by segment when MapKit supplies it. Explicit first U-turns from MapKit appear in navigation, including after rerouting.
- Android navigation uses a custom procedural 3D position marker, with stable orientation, smoother frame updates, and refined road/traffic polyline rendering.
- Maneuver arrows scale with map zoom and screen density, remain visible above traffic, and use solid arrowheads.
- Map theme changes apply immediately, with fewer unnecessary map rebuilds; parking details remain visible during loading.

## iOS

- MapKit traffic colors appear in previews and navigation. Explicit first U-turns from MapKit appear in navigation.
- The custom navigation marker and traffic-aware route styling are supported in active navigation, with improved heading and location updates.

## Web/PWA

- OSRM draws map arrows where a maneuver has a legal alternative and shows an explicit first U-turn when available. Routes without segment traffic data use the default color.
- The procedural 3D marker, turn silhouettes, animated navigation startup, and continuous traffic route rendering are available on Web/PWA.
- The map migrated to Yandex Maps API 3 with improved theme, locale, POI, and interaction handling.
- Maneuver arrows reserve enough space beyond the turn for a straight outgoing shaft and a full-size arrowhead. Arrows hide at scales where the available road is too short.
- Web loads the legacy Yandex SDK only for services that need it and sends fewer redundant route and maneuver updates.
