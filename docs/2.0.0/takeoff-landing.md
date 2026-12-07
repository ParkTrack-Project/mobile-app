# Navigation marker takeoff and landing

Takeoff begins when the front light activates 3,532 ms after the first visible marker frame. The procedural body and attached lamps ease from the ground to normal clearance over 650 ms. Near top-down, the body scales from 0.91 to its approved hovering size around the geographic anchor. The renderer reduces this size change at oblique angles. Shadow radius grows from 0.76 of its hovering radius, opacity decreases from 1.33 of its hovering value, and edge softness increases from 0.52. Ground lighting remains on the map surface and its footprint grows slightly with elevation.

Navigation can end at any time. A visible marker that has started takeoff descends from its current height for 600 ms, switches off the front and internal lights, and fades its rear lights for 200 ms. A marker still in lighting startup hands over immediately. The retained marker represents the last rendered geographic pose and the ordinary location marker returns after the visual handoff. Route guidance, controls and camera updates continue on their normal lifecycle.

The effect runs on Android and Web/PWA and has no dependencies on other 2.0 features. Leaving the view cancels the visual effect. A new navigation session cancels a previous landing and starts its own lighting timeline.

The automated flight tests use controlled timestamps. They cover the startup boundary, midpoint and end of takeoff, landing interrupted by a new session, shadow changes, and the sequence of lamp shutdown. Device rendering and motion still need physical-device validation.
