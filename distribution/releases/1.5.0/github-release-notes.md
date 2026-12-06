# ParkTrack 1.5.0

ParkTrack 1.5.0 improves in-app driving navigation and makes routes easier to read.

## What's new

- A compact emerald 3D marker shows your position and heading during navigation.
- The location arrow moves smoothly between fixes when the car is moving. At stops, it keeps the last direction of travel.
- Use **My location** to return to the route or switch between heading-up and north-up views. The map resumes following seven seconds after manual interaction.
- The map draws upcoming maneuvers reported by the route provider as solid white arrows with a continuous outline. The maneuver card has a larger arrow and distance.
- The bottom panel highlights remaining time and groups distance with estimated arrival. The theme switch appears above **My location** during navigation.

## Fixes and improvements

- Navigation snaps the location arrow to the route when nearby and starts rebuilding the route when the driver is more than 60 m away.
- Traffic appears as a continuous route strip with smooth color transitions and a separate color for the heaviest jams.

## Android

- The regular map and active navigation share network-first positioning with GPS fallback and retain the Wi-Fi reminder. In north-up mode, **My location** uses the standard arrow.
- Route previews show traffic by segment when MapKit supplies it. Explicit first U-turns from MapKit appear in navigation, including after rerouting.

## iOS

- MapKit traffic colors appear in previews and navigation. Explicit first U-turns from MapKit appear in navigation.

## Web/PWA

- OSRM draws map arrows where a maneuver has a legal alternative and shows an explicit first U-turn when available. Routes without segment traffic data use the default color.
- Maneuver arrows reserve enough space beyond the turn for a straight outgoing shaft and a full-size arrowhead. Arrows hide at scales where the available road is too short.
- Web loads the legacy Yandex SDK only for services that need it and sends fewer redundant route and maneuver updates.
