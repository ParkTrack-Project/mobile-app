# Smooth navigation marker movement

Android and Web use the same visual policy for new position fixes. Corrections last 150–600 ms based on the actual fix interval and speed. A 3 m deadband suppresses stationary drift. Large jumps, unusable fix intervals, reroutes, and backgrounding cancel obsolete motion and suppress prediction.

The marker still uses the existing bounded forecast along the matched route, which stops before turns. Android caches distances for each path and reuses its animation controller. The follow command samples the marker path at the end of the camera transition, keeping marker and camera aimed at the same path without a command on every frame.

Authoritative coordinates, ETA, route progress, and instructions remain independent of the marker animation. This feature has no dependency on adaptive zoom or tilt.
