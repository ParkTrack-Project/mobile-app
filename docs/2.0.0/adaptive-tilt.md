# Adaptive navigation tilt

Navigation starts in 2D. The 2D/3D control opts in to adaptive tilt for the current session. Heading-up and north-up remain independent. Manual map gestures suspend follow and tilt uses the existing follow-resume behavior.

At higher speeds the camera looks further ahead. Upcoming turns and a short viewport reduce tilt. Target changes use the existing camera command and are throttled to 700 ms and limited to 7° per update. Unknown, stale, and off-route fixes select the neutral tilt. Maximum adaptive tilt is 38° on Android and Web. Web converts degrees to radians at its SDK boundary.

The feature operates without adaptive zoom. When both are enabled, their targets travel in the same camera command. [Yandex Maps API reference](https://yandex.com/maps-api/docs/js-api/ref/index.html)
