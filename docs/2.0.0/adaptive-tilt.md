# Adaptive navigation tilt

Adaptive tilt runs while navigation follow is active. Heading-up and north-up remain independent. Manual map gestures suspend follow and automatic tilt resumes with the camera.

At higher speeds the camera looks further ahead. Upcoming turns and a short viewport reduce tilt. Target changes use the existing camera command and are throttled to 700 ms and limited to 7° per update. Unknown, stale, and off-route fixes select the neutral tilt. Maximum adaptive tilt is 38° on Android and Web. Web converts degrees to radians at its SDK boundary.

The feature operates independently of adaptive zoom. Integration sends both targets in the same camera command. [Yandex Maps API reference](https://yandex.com/maps-api/docs/js-api/ref/index.html)
