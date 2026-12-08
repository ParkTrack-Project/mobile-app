# Speed limit data availability

The Android Full MapKit 4.19.0 SDK exposes one raw speed-limit value per route geometry edge. The API reference does not specify the value's unit or the unknown sentinel. ParkTrack therefore leaves the speed-limit sign hidden. Current vehicle speed remains available through the existing speed widget. [DrivingRoute API](https://yandex.com/maps-api/docs/mapkit/com/yandex/mapkit/directions/driving/DrivingRoute.html)

The existing Web sources do not provide a verified, directional legal limit. OSRM route profile speed represents the routing cost model. The bundled MapKit SDK also lacks NaviKit's unit-tagged live guidance API, which requires separate SDK access. [OSRM HTTP API](https://project-osrm.org/docs/v26.6.1/http/) · [NaviKit setup](https://yandex.com/maps-api/docs/mapkit/android/generated/navigation/getting_started.html)

Before enabling the sign, verify the Android units and unavailable value against routes with documented posted limits. Preserve geometry and direction when associating the limit with a matched edge. Keep the sign hidden whenever the data or match is unreliable.

The 2.0.0 field-test build uses the bundled MapKit driving router and the
configured Web Yandex/OSRM sources. MapKit route alternatives expose toll
flags and route lane signs through separate APIs. Those capabilities do
not establish the units of the raw edge speed limits. Android's documented
guidance speed-limit API belongs to NaviKit. [MapKit driving route](https://yandex.com/maps-api/docs/mapkit/com/yandex/mapkit/directions/driving/DrivingRoute.html) · [NaviKit guidance](https://yandex.com/maps-api/docs/mapkit/android/generated/navigation/guidance.html)

The diagnostic speed reading describes the moving device. A test of legal
limits needs a known posted limit on the same road and in the same travel
direction, including a section with missing data and a speed-limit change.
