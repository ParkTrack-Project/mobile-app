# Speed limit data availability

The Android Full MapKit 4.19.0 SDK exposes one raw speed-limit value per route geometry edge. The API reference does not specify the value's unit or the unknown sentinel. ParkTrack therefore leaves the speed-limit sign hidden. Current vehicle speed remains available through the existing speed widget. [DrivingRoute API](https://yandex.com/maps-api/docs/mapkit/com/yandex/mapkit/directions/driving/DrivingRoute.html)

The existing Web sources do not provide a verified, directional legal limit. OSRM route profile speed represents the routing cost model. The bundled MapKit SDK also lacks NaviKit's unit-tagged live guidance API, which requires separate SDK access. [OSRM HTTP API](https://project-osrm.org/docs/v26.6.1/http/) · [NaviKit setup](https://yandex.com/maps-api/docs/mapkit/android/generated/navigation/getting_started.html)

Before enabling the sign, verify the Android units and unavailable value against routes with documented posted limits. Preserve geometry and direction when associating the limit with a matched edge. Keep the sign hidden whenever the data or match is unreliable.
