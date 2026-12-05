# ParkTrack 1.5.0

ParkTrack 1.5.0 improves in-app driving navigation and makes routes easier to read.

## What's new

- A compact emerald 3D marker shows your position and heading during navigation.
- The location arrow moves smoothly between fixes when the car is moving. At stops, it keeps the last direction of travel.
- Use **My location** to return to the route or switch between heading-up and north-up views. The map resumes following seven seconds after manual interaction.
- The map marks visible upcoming maneuvers and emphasizes the next one. The maneuver card has a larger arrow and distance.
- The bottom panel highlights remaining time and groups distance with estimated arrival. The theme switch appears above **My location** during navigation.

## Fixes and improvements

- Navigation snaps the location arrow to the route when nearby and starts rebuilding the route when the driver is more than 60 m away.
- Routes are wider and use separate high-contrast colors for light and dark maps.

## Android

- Active navigation uses high-accuracy location updates. The regular map retains network-first positioning and the Wi-Fi reminder.
- Route previews show traffic by segment when MapKit supplies it. Explicit first U-turns from MapKit appear in navigation, including after rerouting.

## iOS

- MapKit traffic colors appear in previews and navigation. Explicit first U-turns from MapKit appear in navigation.

## Web/PWA

- OSRM routes show an explicit first U-turn when one is provided. Routes without segment traffic data use the default color.
