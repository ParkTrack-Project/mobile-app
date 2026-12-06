# Adaptive navigation tilt

Adaptive tilt runs automatically while the navigation camera follows the route. It starts at neutral tilt until a reliable moving fix is available. Heading-up and north-up remain independent. Manual map gestures suspend follow until it resumes through the existing recenter control or timer.

At higher speeds the camera looks further ahead. Upcoming turns and a short viewport reduce tilt. Target changes use the existing camera command and are throttled to 700 ms and limited to 7° per update. Unknown, stale, and off-route fixes select the neutral tilt. Maximum adaptive tilt is 38° on Android and Web. Web converts degrees to radians at its SDK boundary.

The feature operates without adaptive zoom. When both are enabled, their targets travel in the same camera command. [Yandex Maps API reference](https://yandex.com/maps-api/docs/js-api/ref/index.html)
