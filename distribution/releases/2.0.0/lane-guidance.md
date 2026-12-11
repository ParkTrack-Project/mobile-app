# Lane guidance

Android accepts annotated Full MapKit lane signs and their highlighted directions. In the Web OSRM fallback, the route must provide ordered lane metadata at the actual maneuver intersection. Where OSRM exposes no separate recommendation rank, all route-valid lanes receive the recommendation styling. Data comes from the existing route request.

The compact strip preserves source order and draws all supplied directions for each lane. It appears within 300 m of the matching upcoming maneuver while the driver is matched to the route. It hides when guidance is missing, incomplete, or no longer associated with the active maneuver. Yandex Web v3 and parking routes without matching provider metadata omit the strip. No optional features or new SDKs are required.

Tests cover ordered and combined lane directions, route precedence, approach and expiration, unavailable data, and rendering at narrow widths in both themes.
