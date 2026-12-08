# Adaptive navigation zoom

The follow camera keeps 17 as its neutral zoom. It opens the view at higher speeds and zooms closer for upcoming maneuvers. Turn type, approach time, consecutive turn spacing, and available map height shape that target.

The controller uses accepted fix timestamps, filters speed, throttles target changes to 650 ms, and limits each change to 0.66 zoom levels. Stale fixes, off-route positions, and rerouting return to the neutral zoom. Road class is unavailable in the current navigation state.

Android and Web apply the target through their existing follow command. Manual gestures and zoom buttons use the existing follow suspension. Orientation remains independent. This branch has no dependency on adaptive tilt.
