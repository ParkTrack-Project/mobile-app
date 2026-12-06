# ParkTrack — 3D Navigation Position Marker

## 1. Objective

Completely replace the existing navigation position marker with a custom, original ParkTrack 3D marker.

The marker must resemble a compact, futuristic, emerald-green, arrow-shaped hovering vehicle with a clean aerodynamic body, two symmetrical red rear lights, subtle white illumination underneath the front tip, and a circular ground shadow.

The design must be minimalistic, recognizable, visually refined, and readable even at small screen sizes.

The application uses Flutter. Integrate the marker into the existing map rendering architecture.

## 2. Body Geometry

The marker must be an actual three-dimensional object, not a flat image, billboard, conventional map pin, or standard navigation icon.

The body is symmetrical along its longitudinal axis.

When viewed directly from above, its silhouette is a compact triangular arrow with:

- A short, smoothly rounded front tip.
- Two slightly convex sides widening towards the rear.
- Two rounded rear corners.
- A shallow, concave V-shaped rear edge.
- No elongated nose, circular rear section, additional wings, or decorative protrusions.

Body proportions:

- Length L: 100%.
- Maximum width W: 93% of L.
- Maximum body height H: 30% of L.
- Rear notch depth: 14% of L.
- Hovering clearance above the map: 5.5% of L.
- Front tip rounding radius: approximately 6% of W.
- Rear corner rounding radius: approximately 7% of W.
- Edge bevel radius: approximately 2% of W.

### Normalized geometry

Use a local coordinate system:

- X: lateral axis, from -0.5 W to +0.5 W.
- Y: longitudinal axis, from 0 at the front to 1.0 L at the rear.
- Z: vertical axis, with 0 representing the bottom of the body.

The bottom footprint must follow this normalized Bézier path, where X is expressed in units of W and Y in units of L:

```text
M  0.00  0.00
C  0.09  0.00   0.16  0.07   0.24  0.23
C  0.35  0.45   0.45  0.69   0.49  0.85
C  0.53  0.98   0.47  1.02   0.37  0.98
L  0.00  0.86
L -0.37  0.98
C -0.47  1.02  -0.53  0.98  -0.49  0.85
C -0.45  0.69  -0.35  0.45  -0.24  0.23
C -0.16  0.07  -0.09  0.00   0.00  0.00
Z
```

Normalize the resulting footprint to the specified maximum width and length.

Use the following key upper-surface control points, expressed as (X/W, Y/L, Z/L):

```text
Front tip:         ( 0.00, 0.02, 0.04)
Central ridge end: ( 0.00, 0.70, 0.30)
Right rear corner: ( 0.44, 0.93, 0.17)
Left rear corner:  (-0.44, 0.93, 0.17)
```

Construct two continuous sloping roof surfaces extending from the rounded front tip to the rear corners and central ridge.

Connect the upper surfaces to the bottom footprint using continuous beveled side and rear surfaces.

### Surface structure

The body must visually consist of:

1. Left upper sloping surface.
2. Right upper sloping surface.
3. Darker left rear surface.
4. Darker right rear surface.
5. Narrow, rounded transitions between surfaces.

A subtle longitudinal ridge separates the two upper surfaces. It must be formed by actual geometry and lighting, not a drawn line.

The central ridge terminates approximately 70% of the way from the front tip to the rear, creating a Y-shaped intersection between the upper and rear surfaces.

The front surfaces must slope gradually upwards towards the rear. The rear surfaces must descend considerably more steeply, approximately 65–75 degrees relative to the map plane, resembling the relatively vertical rear section of a station wagon.

Do not make the rear surface horizontal, excessively elongated, spherical, or completely flat across the entire rear width.

Keep the overall volume compact. The marker must not resemble a bulky gemstone, a pyramid, a rounded capsule, or a complex spaceship.

## 3. Body Colors and Materials

Use a deep emerald-green palette consistent with ParkTrack branding.

Target rendered sRGB colors:

| Surface | Color |
|---|---|
| Highlight near the front | `#4EB464` |
| Illuminated upper surface | `#2B9D57` |
| Main emerald green | `#13834B` |
| Shaded upper surface | `#0F7445` |
| Lower upper-surface gradient | `#07693B` |
| Dark rear surface | `#013D1D` |
| Deepest rear shading | `#00341A` |

These are target appearance colors after lighting, not individual solid-colored polygons.

The upper surfaces must have smooth gradients:

- Brighter near the front tip.
- Progressively darker towards the rear.
- Left surface slightly brighter than the right surface.
- Rear surfaces substantially darker than the upper surfaces.
- Subtle highlights along rounded edges.

Material properties:

- Opaque emerald-green material.
- Satin finish with restrained gloss.
- PBR roughness: approximately 0.40.
- Metallic factor: approximately 0.15.
- Moderate ambient illumination.
- Soft directional key light from the upper-left/front direction.
- No mirror-like reflections.
- No strong specular hotspots.
- No textures, patterns, logos, outlines, white arrows, symbols, or decorative lines on the roof.

The body must have clear three-dimensional volume while remaining visually simple.

Maintain consistent emerald-green styling in light and dark themes. Do not recolor the entire marker when switching themes.

## 4. Rear Lights

Add exactly two symmetrical red rear lights integrated into the lower outer corners of the body.

Their appearance should resemble minimalist automotive LED taillights.

Each light must:

- Follow the curved shape of its respective rear corner.
- Have a thin, gently curved crescent shape.
- Be wider near the outer corner and gradually taper towards the center.
- Have smoothly rounded ends.
- Have a slightly softened boundary.
- Remain visually separate from the opposite light.

Do not use circles, rectangular light blocks, sharp triangular shapes, or a continuous rear light bar.

Dimensions of each light:

- Width: 19% of W.
- Maximum thickness: 4.5% of L.
- Position: near the outermost rear corner.
- Height above the bottom surface: approximately 3–6% of L.

Light colors:

- Bright central highlight: `#FFE9E2`.
- Main illuminated red: `#FF5048`.
- Outer red shading: `#C52B27`.
- Diffused glow: `#FF3838`.

The central highlight must remain thin and transition smoothly into the surrounding red.

Add a restrained red glow around each light and a small reflection on the map beneath and immediately behind it.

At the default marker size:

- Glow radius: approximately 3 dp.
- Maximum glow opacity: 20–25%.
- Ground reflection radius: approximately 4 dp.

The lights must be noticeable without attracting excessive attention or obscuring nearby map details.

Do not use flashing, pulsing, animated neon effects, large red halos, or brake-light animations.

## 5. Front Illumination

The front of the marker must not contain any visible white arrow, white roof marking, white triangle, or white-colored body section.

Instead, create a subtle white headlight effect originating from underneath the front tip.

The light must illuminate the map surface immediately in front of the marker.

Strict requirements:

- The source is located underneath the nose, not on the roof.
- The illuminated patch lies entirely in the map plane.
- No volumetric beam, airborne glow, or floating white sphere.
- No visible light source above the marker.
- The upper front surface remains emerald green.
- The light rotates together with the marker.

At the default marker size:

- Visible illumination extends approximately 4–5 dp beyond the front tip.
- Maximum illuminated width: approximately 10–12 dp.
- Shape: compact, softly feathered ellipse aligned with the direction of movement.
- Color: neutral white, `#FFFFFF`.
- Maximum ground-overlay opacity: approximately 35%.
- Opacity fades smoothly to zero at the edges.

The resulting spot may appear slightly lime-tinted when illuminating the green route line because the underlying route color must remain visible.

Implement the light as a ground-projected decal, textured plane, or equivalent map-plane rendering effect. Do not implement it as a screen-space glow attached to the upper tip.

## 6. Hovering Effect and Ground Shadow

The marker must appear to float slightly above the map, as if supported by an invisible air cushion.

The hover height is fixed relative to the model dimensions. Do not animate vertical movement.

Render a separate circular shadow underneath the marker:

- Shape: circular in world coordinates.
- Diameter: approximately 105% of W.
- Color: `#000000`.
- Maximum opacity: approximately 23%.
- Shadow center: aligned with the marker's ground anchor, with a small rearward offset of approximately 7% of L.
- Edge feathering: approximately 10–15% of the shadow radius.

The shadow must have a recognizable circular shape with moderately softened boundaries. It must not be excessively blurred or resemble a large dark cloud.

The shadow must lie flat on the map surface and naturally become elliptical when the camera is tilted.

The marker must be visibly separated from its shadow in 3D perspective.

Do not add a visible physical platform, glowing ring, pedestal, or accuracy circle.

## 7. Marker Size and Zoom Adaptation

The previous navigation marker was too large. The new marker must be significantly more compact.

Default dimensions in a top-down street-level navigation view:

- Length: 37 logical pixels (dp).
- Width: approximately 34.4 dp.
- Body height equivalent: approximately 11.1 dp.
- Hover clearance equivalent: approximately 2 dp.

These dimensions exclude the surrounding shadow and light effects.

Use smooth zoom-dependent scaling.

For standard Web Mercator zoom levels, use the following target top-down dimensions:

| Zoom | Marker length |
|---|---:|
| 18 and above | 37 dp |
| 17 | 34 dp |
| 16 | 31 dp |
| 15 | 28 dp |
| 14 | 25 dp |
| 13 | 22 dp |
| 12 | 19 dp |
| 10 and below | 16 dp |

Interpolate continuously between values.

If the current map SDK uses a different zoom convention, convert these thresholds to equivalent geographic scales.

Scale the entire marker, including its body, lights, shadow, and hovering clearance, proportionally.

The marker must never disappear completely when zooming out. Its silhouette and heading must remain recognizable at every supported zoom level.

Use logical pixels rather than physical device pixels.

## 8. 2D and 3D Rendering

Use the same actual 3D model in both map modes.

### 2D mode

When the camera looks vertically down:

- Display the true top-down projection of the model.
- Preserve the triangular silhouette and V-shaped rear edge.
- Both roof surfaces must remain visible.
- Rear lights must remain readable.
- The ground shadow must appear circular.
- The front light must illuminate the map immediately beyond the nose.

### 3D mode

When the camera is tilted:

- Apply the same camera projection as the map.
- Naturally foreshorten the model according to perspective.
- Reveal the appropriate upper, side, and rear surfaces.
- Preserve the actual model height and hovering clearance.
- Project the shadow and headlight onto the map plane.
- Render lights on their actual three-dimensional body surfaces.

The marker must not remain vertically aligned with the screen when the map is tilted.

Do not simulate perspective by switching between several predefined images, applying a simple vertical scale transform, or rotating a flat bitmap.

The marker must remain geometrically correct at arbitrary combinations of camera bearing, camera tilt, zoom, and vehicle heading.

## 9. Position and Rotation

The model's ground anchor must correspond to the existing navigation position coordinate.

Use the center of the model footprint as its local rotation pivot, positioned approximately 57% of L from the front tip.

The front tip must point in the actual navigation heading.

- Reuse the existing heading and location tracking logic.
- Respect map bearing in North-Up and Heading-Up modes.
- Preserve existing position interpolation and camera-follow behavior.
- Interpolate heading through the shortest angular rotation path.
- Avoid sudden jumps when heading crosses 0/360 degrees.
- Do not introduce independent movement, oscillation, bouncing, or artificial banking.

The body, rear lights, front ground illumination, and shadow must move together as one coordinated object.

## 10. Flutter Implementation

First inspect the existing Flutter map integration and determine which map renderer is currently used.

Implement the model using the existing renderer's native 3D model support or custom world-space rendering layer whenever available.

Recommended architecture:

- One reusable 3D mesh with beveled geometry.
- One shared body material.
- Two emissive rear-light surfaces.
- One ground-plane headlight decal.
- One ground-plane shadow decal.
- One shared navigation position and orientation controller.

Prefer a lightweight local GLB/glTF model if the existing map renderer supports it. Otherwise, generate and render the geometry procedurally.

If the Flutter map plugin does not expose the necessary native 3D rendering functionality, extend its native integration or implement a custom rendering layer using the map's camera matrices.

Do not fall back to a flat Flutter widget or screen-facing sprite.

A custom renderer must use the actual map view-projection transformation, including perspective, tilt, bearing, zoom, and geographic position.

Render the ground effects beneath the body but above the map surface and route line. Avoid covering unrelated map labels or UI controls.

Generate the model and all materials locally. Do not use remote assets or third-party navigation-marker graphics.

Keep the geometry lightweight, preferably below 3,000 triangles, with reusable GPU buffers and materials.

Do not regenerate the mesh, reload assets, or create a separate Flutter platform view on every location update or camera movement.

Centralize all geometry, color, lighting, shadow, and scaling parameters in a dedicated navigation marker configuration.

## 11. Acceptance Criteria

The implementation is complete only if:

- The marker has a compact, rounded triangular silhouette with a V-shaped rear.
- Its body is emerald green with two clearly recognizable upper surfaces and darker, steeper rear surfaces.
- No white arrow or white marking exists on the roof.
- Two small, curved, symmetrical red rear lights are present.
- The front light illuminates only a short area of the map underneath and ahead of the nose.
- A circular, moderately feathered ground shadow creates a subtle hovering effect.
- The marker is substantially smaller than the previous golden navigation arrow.
- The model naturally changes its projected appearance when the map camera tilts or rotates.
- All components maintain correct relative positions at every camera angle.
- The marker remains clear in both light and dark themes and at every supported zoom level.
- No large glow effects obscure the route, road markings, buildings, or other map details.
- Navigation remains smooth without noticeable rendering-performance degradation.

Verify the result from directly above, directly in front, directly behind, both sides, and intermediate three-quarter angles.

Test map camera tilts of 0°, 30°, 45°, and 60°, multiple map bearings, and all representative zoom levels in both themes.

Replace the old navigation marker completely. Do not modify the regular map browsing location marker, traffic colors, route line, maneuver arrows, routing algorithms, location tracking, navigation controls, or unrelated interface elements.