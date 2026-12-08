# Next street name

Android reads the toponym attached to the upcoming MapKit maneuver. The Web OSRM fallback reads the name from the step that starts at the maneuver, including supported exits, forks, merges, and roundabout exits. Both sources align names to the active route geometry and hide the label for an unnamed road, an ambiguous match, or a route without annotated names. Yandex Web v3 does not expose an outgoing road name in its public route response.

The compact label fits next to the existing maneuver icon and distance, truncates long names visually, and includes the full name in the accessibility label. It makes no extra network requests. No optional features are required.

Tests cover native metadata transport and U-turn geometry remapping, OSRM outgoing-step names, route progress between two named maneuvers, suppression without matching metadata, and narrow-screen card layout.
