"""Build the original ParkTrack navigation marker GLB using only Python stdlib."""

import json
import math
from pathlib import Path
import struct
import zlib


WIDTH = 0.885
PIVOT = 0.57
CLEARANCE = 0.055
RIDGE = (0, 0.642, 0.332)
TIP = (0, 0, 0.078)
DISPLAY_SCALE = 1.4
ZOOM_LENGTHS = [(10, 16), (12, 19), (13, 22), (14, 25), (15, 28),
                (16, 31), (17, 34), (18, 37)]
RIM_SUBDIVISION = 2
ROOF_CORNER = 20 * RIM_SUBDIVISION


def mix(a, b, t):
    return a + (b - a) * t


def lerp(a, b, t):
    return tuple(mix(x, y, t) for x, y in zip(a, b))


def bezier(points, t):
    while len(points) > 1:
        points = [lerp(a, b, t) for a, b in zip(points, points[1:])]
    return points[0]


def linear(channel):
    channel /= 255
    return channel / 12.92 if channel <= 0.04045 else ((channel + 0.055) / 1.055) ** 2.4


def color(rgb, alpha=1):
    return (*map(linear, bytes.fromhex(rgb)), alpha)


def png(width, height, rgba):
    def chunk(name, data):
        return (struct.pack('>I', len(data)) + name + data +
                struct.pack('>I', zlib.crc32(name + data)))
    stride = width * 4
    rows = b''.join(b'\0' + rgba[start:start+stride] for start in range(0, len(rgba), stride))
    return (b'\x89PNG\r\n\x1a\n' + chunk(b'IHDR', struct.pack('>IIBBBBB', width, height, 8, 6, 0, 0, 0)) +
            chunk(b'IDAT', zlib.compress(rows, 9)) + chunk(b'IEND', b''))


def srgb(linear_channel):
    return (12.92 * linear_channel if linear_channel <= .0031308 else
            1.055 * linear_channel**(1 / 2.4) - .055)


class Surface:
    def __init__(self, name, material):
        self.name = name
        self.material = material
        self.positions = []
        self.patches = []
        self.indices = []

    def add(self, point):
        x, y, z = point
        # glTF is Y-up, with the nose facing local -Z.
        self.positions.append((x, z, y - PIVOT))
        return len(self.positions) - 1

    def grid(self, points, flip=False):
        self.patches.append([[tint for _, tint in row] for row in points])
        rows = [[self.add(point) for point, _ in row] for row in points]
        for upper, lower in zip(rows, rows[1:]):
            for a, b, c, d in zip(upper, upper[1:], lower, lower[1:]):
                self.indices.extend((a, b, c, b, d, c) if flip else (a, c, b, b, c, d))

    def gradient_atlas(self, premultiplied):
        # MapKit requires UV coordinates and color textures on model meshes.
        # Extrude each patch into its gutter so lower mip levels can filter
        # narrow, tilted surfaces without picking up the adjacent patches.
        tile = 128 if self.material == 1 else 256
        gutter = tile // 8
        extent = tile - 2*gutter - 1
        height = tile * (1 << (len(self.patches)-1).bit_length())
        uv = []
        rgba = bytearray()
        for patch_index, patch in enumerate(self.patches):
            rows, columns = len(patch), len(patch[0])
            uv.extend(
                ((gutter+.5 + across*extent/(columns-1)) / tile,
                 (tile*patch_index+gutter+.5 + along*extent/(rows-1)) / height)
                for along in range(rows) for across in range(columns)
            )
            for y in range(tile):
                along = max(0, min(1, (y-gutter)/extent))*(rows-1)
                a = min(rows-2, int(along))
                for x in range(tile):
                    across = max(0, min(1, (x-gutter)/extent))*(columns-1)
                    b = min(columns-2, int(across))
                    tint = lerp(lerp(patch[a][b], patch[a][b+1], across-b),
                                lerp(patch[a+1][b], patch[a+1][b+1], across-b), along-a)
                    opacity = tint[3]
                    rgb = [srgb(channel) * (opacity if premultiplied else 1) for channel in tint[:3]]
                    rgba.extend(round(max(0, min(1, v))*255) for v in (*rgb, opacity))
        rgba.extend(bytes(tile * height * 4 - len(rgba)))
        return uv, png(tile, height, rgba)

    def normals(self):
        # Accumulate area-weighted normals within each surface patch. The two
        # roof patches have independent normals to keep the central ridge.
        vectors = [[0., 0., 0.] for _ in self.positions]
        for a, b, c in zip(*[iter(self.indices)] * 3):
            u = tuple(v - w for v, w in zip(self.positions[b], self.positions[a]))
            v = tuple(v - w for v, w in zip(self.positions[c], self.positions[a]))
            normal = (u[1]*v[2] - u[2]*v[1], u[2]*v[0] - u[0]*v[2], u[0]*v[1] - u[1]*v[0])
            for index in (a, b, c):
                for axis in range(3):
                    vectors[index][axis] += normal[axis]
        return [tuple(n / math.hypot(*v) for n in v) if any(v) else (0, 1, 0)
                for v in vectors]


def rim():
    # Top edge, from the short rounded nose around one rear corner to the V.
    curves = [
        (8, [(0, 0, .078), (.062, 0, .078), (.134, .133, .109), (.204, .289, .122)]),
        (10, [(.204, .289, .122), (.305, .502, .137), (.412, .737, .152), (.436, .851, .162)]),
        (8, [(.436, .851, .162), (.465, .961, .146), (.405, 1.031, .111), (.335, .983, .103)]),
        (8, [(.335, .983, .103), (.252, .947, .097), (.084, .890, .102), (0, .875, .108)]),
    ]
    points = [TIP]
    for count, controls in curves:
        count *= RIM_SUBDIVISION
        points.extend(bezier(controls, i / count) for i in range(1, count + 1))
    length = max(p[1] for p in points)
    half_width = max(p[0] for p in points)
    return [(x * WIDTH / (2 * half_width), y / length, z) for x, y, z in points]


def body_tint(point, side, roof, across):
    x, y, _ = point
    if not roof:
        tint = lerp(color('00160F'), color('006136'), .27 * across + .44 * abs(x) / WIDTH)
        corner = math.exp(-((abs(x)-.381)/.079)**2 - ((y-.965)/.071)**2)
        return lerp(tint, color('9D2815'), .39 * corner)
    # Bake the key/fill balance into the mesh to keep the ParkTrack palette
    # consistent as the basemap changes its lighting and theme.
    dark = color('00663B' if side < 0 else '003C25')
    tint = lerp(dark, color('7FF09A'), math.exp(-13 * y**1.6))
    reflection = math.exp(-((y-.40)/.27)**2 - ((across-.43)/.34)**2)
    tint = lerp(tint, color('09C475'), (.46 if side < 0 else .22) * reflection)
    rim_light = (.56 if side < 0 else .31) * across**10 * (1 - .56*y)
    return lerp(tint, color('23DA89'), rim_light)


def roof_point(ridge, boundary, across, crown):
    x, y, z = lerp(ridge, boundary, across)
    z += crown * math.sin(math.pi*across) * abs(boundary[0]) / (WIDTH / 2)
    return x, y, z


def body_surface():
    body = Surface('Emerald body', 1)
    outline = rim()
    # Negative X is the reference's brighter roof. Samples in the corner
    # continue onto the rear surface and carve the Y-shaped junction.
    for side in (-1, 1):
        edge = [(x*side, y, z) for x, y, z in outline]
        for roof, samples in ((True, edge[:ROOF_CORNER+1]), (False, edge[ROOF_CORNER:])):
            rows = []
            for boundary in samples:
                _, y, _ = boundary
                ridge = lerp(TIP, RIDGE, min(1, y / edge[ROOF_CORNER][1])) if roof else RIDGE
                crown = .019 + (.018 * math.sin(math.pi*y/edge[ROOF_CORNER][1]) if roof else 0)
                row = []
                for step in range(7):
                    t = step / 6
                    p = roof_point(ridge, boundary, t, crown)
                    row.append((p, body_tint(p, side, roof, t)))
                rows.append(row)
            body.grid(rows, flip=side < 0)

        rows = []
        for i, (x, y, z) in enumerate(edge):
            # A rounded skirt rolls under the bevel, keeping the light's
            # outer corner exposed in the direct overhead projection.
            rings = [(x, y, z), (x*.995, mix(PIVOT, y, .994), mix(CLEARANCE, z, .74)),
                     (x*.975, mix(PIVOT, y, .979), mix(CLEARANCE, z, .28)),
                     (x*.944, mix(PIVOT, y, .958), CLEARANCE), (0, PIVOT, CLEARANCE)]
            rows.append([
                (p, lerp(body_tint((x, y, z), side, i <= ROOF_CORNER, 1),
                         color('00170F'), min(1, ring*.32)))
                for ring, p in enumerate(rings)
            ])
        body.grid(rows, flip=side < 0)
    return body


def rear_lights():
    leds = Surface('Rear LEDs', 2)
    glow = Surface('Rear LED glow', 3)
    outline = rim()
    # The halo crosses the seam near the corners. Include the adjacent roof
    # edges so the projection remains continuous there.
    halo_edge = outline[ROOF_CORNER - 2 * RIM_SUBDIVISION:]
    for side in (-1, 1):
        core_rows = []
        glow_rows = []
        for step in range(25):
            t = step / 24
            at = mix(20.3, 28.7, t) * RIM_SUBDIVISION
            index = int(at)
            boundary = lerp(outline[index], outline[index+1], at - index)
            taper = math.sin(math.pi*t)**.62 * mix(1.25, .48, t)
            dx = outline[index+1][0] - outline[index-1][0]
            dy = outline[index+1][1] - outline[index-1][1]
            length = math.hypot(dx, dy)
            outward = (dy / length, -dx / length)
            inset = mix(.016, .033, t)

            def lens_position(offset, lift):
                x = boundary[0] + outward[0] * (offset-inset)
                y = boundary[1] + outward[1] * (offset-inset)
                direction = (x, y - RIDGE[1])
                for a, b in zip(halo_edge, halo_edge[1:]):
                    ax, ay = a[0], a[1]-RIDGE[1]
                    sx, sy = b[0]-a[0], b[1]-a[1]
                    divisor = direction[0]*sy - direction[1]*sx
                    if abs(divisor) < 1e-8:
                        continue
                    edge_t = (ax*direction[1] - ay*direction[0]) / divisor
                    if 0 <= edge_t <= 1:
                        radius = (ax*sy - ay*sx) / divisor
                        _, _, z = roof_point(RIDGE, lerp(a, b, edge_t), 1/radius, .019)
                        return side*x, y, max(CLEARANCE, z)+lift
                return side*x, y, boundary[2]+lift

            core_row = []
            glow_row = []
            for cross, shade in [(-1, 'EA291A'), (-.65, 'FF5036'), (-.30, 'FFDECF'),
                                  (.05, 'FFFDFC'), (.43, 'FFF0E1'), (.72, 'FF593F'),
                                  (1, 'F52B1E')]:
                core_row.append((lens_position(.034*cross*taper, .009), color(shade)))
            for cross, opacity in [(-1, 0), (-.66, .19), (-.34, .51), (0, .27),
                                   (.34, .54), (.66, .22), (1, 0)]:
                spread = .109 * math.sin(math.pi*t)**.32
                glow_row.append((lens_position(spread*cross, .025), color('FF3626', opacity*taper)))
            core_rows.append(core_row)
            glow_rows.append(glow_row)
        leds.grid(core_rows, flip=side < 0)
        glow.grid(glow_rows, flip=side < 0)
    return leds, glow


def ground_effects(lights=True):
    ground = Surface('Ground effects', 0)

    def decal(x, y, z, rx, ry, rgb, stops):
        rows = []
        for r, alpha in stops:
            rows.append([
                ((x + rx*r*math.cos(a), y + ry*r*math.sin(a), z), color(rgb, alpha))
                for a in (2*math.pi*i/40 for i in range(41))
            ])
        ground.grid(rows, flip=True)

    decal(0, 0.64, .006, .465, .465, '000000', [(0, .23), (.38, .225),
          (.68, .177), (.85, .10), (.94, .047), (1, 0)])
    if not lights:
        return ground
    decal(0, -.064, .008, .159, .216, 'FFFFFF', [(0, .89), (.20, .84),
          (.39, .69), (.60, .40), (.78, .17), (.91, .045), (1, 0)])
    for side in (-1, 1):
        decal(side*.378, .975, .008, .172, .162, 'FF3024', [(0, .74),
              (.25, .60), (.47, .40), (.68, .19), (.87, .055), (1, 0)])
    return ground


def build_glb(lights=True):
    surfaces = (ground_effects(lights), body_surface(), *(rear_lights() if lights else ()))
    gltf = {
        'asset': {'version': '2.0', 'generator': 'ParkTrack'},
        'extensionsUsed': ['KHR_materials_unlit'],
        'extras': {'zoomLengths': [[zoom, round(length*DISPLAY_SCALE, 1)]
                                   for zoom, length in ZOOM_LENGTHS]},
        'scene': 0, 'scenes': [{'nodes': list(range(len(surfaces)))}],
        'nodes': [], 'meshes': [], 'bufferViews': [], 'accessors': [],
        'images': [], 'textures': [],
        'samplers': [{'magFilter': 9729, 'minFilter': 9987, 'wrapS': 33071, 'wrapT': 33071}],
        'materials': [
            {'name': 'Ground decals', 'alphaMode': 'BLEND', 'doubleSided': True,
             'extensions': {'KHR_materials_unlit': {}}},
            {'name': 'Emerald satin', 'pbrMetallicRoughness': {
                'metallicFactor': .15, 'roughnessFactor': .34},
             'extensions': {'KHR_materials_unlit': {}}},
            {'name': 'Emissive LED', 'doubleSided': True,
             'emissiveFactor': [0.28, 0.015, 0.009],
             'extensions': {'KHR_materials_unlit': {}}},
            {'name': 'LED bloom', 'alphaMode': 'BLEND', 'doubleSided': True,
             'extensions': {'KHR_materials_unlit': {}}},
        ],
    }
    binary = bytearray()

    def buffer_view(data, **options):
        view = len(gltf['bufferViews'])
        gltf['bufferViews'].append({'buffer': 0, 'byteOffset': len(binary),
                                   'byteLength': len(data), **options})
        binary.extend(data)
        binary.extend(bytes(-len(binary) % 4))
        return view

    def accessor(values, width, fmt, target):
        flat = values if width == 1 else [channel for v in values for channel in v]
        view = buffer_view(struct.pack(f'<{len(flat)}{fmt}', *flat), target=target)
        item = {'bufferView': view, 'componentType': 5123 if fmt == 'H' else 5126,
                'count': len(values), 'type': 'SCALAR' if width == 1 else f'VEC{width}'}
        if target == 34962 and width == 3:
            item.update(min=list(map(min, zip(*values))), max=list(map(max, zip(*values))))
        gltf['accessors'].append(item)
        return len(gltf['accessors']) - 1

    for surface in surfaces:
        material = gltf['materials'][surface.material]
        # MapKit composites unlit translucent textures with premultiplied
        # alpha. Mark the convention so the web renderer uses the same atlas.
        premultiplied = material.get('alphaMode') == 'BLEND'
        if premultiplied:
            material['extras'] = {'premultipliedAlpha': True}
        uv, texture = surface.gradient_atlas(premultiplied)
        gltf['images'].append({'mimeType': 'image/png', 'bufferView': buffer_view(texture)})
        gltf['textures'].append({'sampler': 0, 'source': surface.material})
        pbr = material.setdefault('pbrMetallicRoughness', {})
        pbr['baseColorTexture'] = {'index': surface.material}
        gltf['nodes'].append({'mesh': len(gltf['meshes'])})
        gltf['meshes'].append({'name': surface.name, 'primitives': [{
            'attributes': {
                'POSITION': accessor(surface.positions, 3, 'f', 34962),
                'NORMAL': accessor(surface.normals(), 3, 'f', 34962),
                'TEXCOORD_0': accessor(uv, 2, 'f', 34962),
            },
            'indices': accessor(surface.indices, 1, 'H', 34963),
            'material': surface.material,
        }]})
    gltf['buffers'] = [{'byteLength': len(binary)}]
    header = json.dumps(gltf, separators=(',', ':')).encode()
    header += b' ' * (-len(header) % 4)
    return (struct.pack('<4sII', b'glTF', 2, 28+len(header)+len(binary)) +
            struct.pack('<I4s', len(header), b'JSON') + header +
            struct.pack('<I4s', len(binary), b'BIN\0') + binary)


if __name__ == '__main__':
    output = Path(__file__).resolve().parents[1] / 'assets' / 'navigation_marker.glb'
    output.write_bytes(build_glb())
    output.with_name('navigation_marker_unlit.glb').write_bytes(build_glb(lights=False))
