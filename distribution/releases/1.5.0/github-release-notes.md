# ParkTrack 1.5.0

ParkTrack 1.5.0 makes driving directions and destinations easier to read on Android and the web.

## What's new

- A compact emerald 3D marker shows your position and heading. When navigation starts, its indicators flash twice before the rear lights and headlight come on.
- A simple pin marks selected places and route destinations. The regular location marker uses its familiar red color.
- Upcoming maneuvers appear on the map. The next-turn card gives the arrow and distance more room, and the trip panel highlights remaining time and estimated arrival.
- Use **My location** to return to the route or switch between heading-up and north-up. The theme switch is accessible during navigation.

## Fixes and improvements

- Navigation follows the route more smoothly between location updates, keeps your last direction of travel at stops, and recalculates when you leave the route.
- Route lines are wider and use higher-contrast colors in light and dark themes.

## Android

- Route previews show traffic by segment when MapKit supplies it. When MapKit includes a U-turn at the start of a route, navigation displays it.

## Web/PWA

- Navigation displays a U-turn at the start of an OSRM route when the route includes one. Sections without traffic data use the default route color.
