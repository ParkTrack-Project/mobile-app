# Navigation marker body roll

On Android and Web/PWA, the visual body banks inward when real, timestamped course changes agree with the matched route. The estimator filters speed and angular velocity and limits the angle to 6°. The renderers ease each target over 240 ms and retain the independent camera, heading, position and lighting controls. The attached lights roll with the body. Ground effects stay in the map plane.

The estimator requires forward progress on the same route within 15 m of its geometry and movement of at least 4 km/h. It returns neutral at stops, when routing confidence is lost or when the route changes. A 2.4 s timeout returns the marker to neutral if fresh measurements stop. Straight matched geometry, device compass updates and camera movements do not provide evidence of a turn.

This feature has no dependency on the other 2.0 features. Its geometry and timing tests use synthetic fixes and controlled clocks. Fine calibration on real road traces and physical-device rendering remain to be verified.
