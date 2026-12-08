#!/usr/bin/env python3
"""Summarize a ParkTrack navigation diagnostics ZIP locally."""

import argparse
from collections import Counter, defaultdict
import json
import math
import statistics
import zipfile


def distance(a, b):
    if any(p.get(key) is None for p in (a, b) for key in ('latitude', 'longitude')):
        return 0
    lat, next_lat = (math.radians(p['latitude']) for p in (a, b))
    angle = math.radians(b['longitude'] - a['longitude'])
    h = math.sin((next_lat - lat) / 2) ** 2 + math.cos(lat) * math.cos(next_lat) * math.sin(angle / 2) ** 2
    return 12742000 * math.asin(math.sqrt(max(0, min(1, h))))


def median(values):
    return statistics.median(values) if values else 0


def cadence(events):
    intervals = [(b['tUs'] - a['tUs']) / 1e6 for a, b in zip(events, events[1:])]
    if not intervals or sum(intervals) <= 0:
        return f'{len(events)} observations'
    return f'{len(events)} observations, {len(intervals) / sum(intervals):.2f} Hz, max gap {max(intervals):.2f} s'


def read(path):
    by_type = defaultdict(list)
    with zipfile.ZipFile(path) as archive:
        manifest = json.loads(archive.read('manifest.json'))
        if manifest.get('version') != 1:
            raise ValueError('unsupported manifest version')
        with archive.open('events.jsonl') as stream:
            for line in stream:
                row = json.loads(line)
                by_type[row['event']].append(row)
    return manifest, by_type


def report(path):
    info, events = read(path)
    print(f"{info.get('appVersion', '?')}+{info.get('buildNumber', '?')} {info.get('gitCommit', '')}")
    print(f"Schema {info.get('schemaVersion', 1)} (legacy-compatible)")
    print(f"Platform {info.get('platform', '?')}, recovered {info.get('recovered', False)}")
    print(f"Initial state snapshot: {'recorded' if events.get('location_state') else 'not recorded'}")
    raw = defaultdict(list)
    for event in events['raw_location']:
        raw[event['source']].append(event)
    accepted = [item for item in events['location_decision'] if item.get('accepted')]
    rejected = Counter(item.get('reason', 'unknown') for item in events['location_decision'] if not item.get('accepted'))
    for source, rows in sorted(raw.items()):
        newest = -1
        fresh = []
        for row in rows:
            measured = row.get('measurementMs') or 0
            if measured > newest:
                newest = measured
                fresh.append(row)
        age = [row['ageMs'] for row in rows if row.get('ageMs') is not None]
        print(f'{source}: {cadence(rows)} received, {cadence(fresh)} distinct advancing, median age {median(age):.0f} ms')
    print(f'Accepted: {cadence(accepted)}')
    print(f'Rejection reasons: {dict(rejected)}')
    changes = Counter((a['source'], b['source']) for a, b in zip(accepted, accepted[1:]) if a['source'] != b['source'])
    print(f'Provider switches: {dict(changes)}')
    last_by_source = {}
    distances = []
    for item in events['raw_location']:
        source = item['source']
        for other, last in last_by_source.items():
            if source != other and abs(item['measurementMs'] - last['measurementMs']) <= 750:
                distances.append(distance(last, item))
        last_by_source[source] = item
    if distances:
        print(f'Concurrent provider disagreement: median {median(distances):.1f} m, max {max(distances):.1f} m')
    nav = events['navigation']
    visual = events['visual']
    print(f'Navigation: {cadence(nav)}. Visual samples: {cadence(visual)}')
    zeros = sum(1 for a, b in zip(nav, nav[1:]) if b.get('speedKmh') == 0 and distance(a, b) > 2)
    jumps = 0
    freezes = 0
    still_since = None
    for a, b in zip(visual, visual[1:]):
        dt = (b['tUs'] - a['tUs']) / 1e6
        moved = distance(a, b)
        jumps += dt <= 1 and moved > max(18, dt * 30)
        if moved < .2 and (b.get('speedMps') or 0) > 1:
            still_since = a['tUs'] if still_since is None else still_since
        elif still_since is not None:
            freezes += a['tUs'] - still_since >= 2e6
            still_since = None
    print(f'Candidates for review: {zeros} zero-speed updates with motion, {freezes} pose freezes, {jumps} pose jumps')
    trim_errors = [abs(row['trimMeters'] - row['visualMeters']) for row in visual
                   if row.get('trimMeters') is not None and row.get('visualMeters') is not None]
    if trim_errors:
        print(f'Median/max trim offset: {median(trim_errors):.1f}/{max(trim_errors):.1f} m')
    camera = [(a, b) for a, b in zip(visual, visual[1:]) if a.get('following') and b.get('following')]
    camera_jumps = sum(
        abs(((b.get('cameraBearing') or 0) - (a.get('cameraBearing') or 0) + 180) % 360 - 180) > 45
        or abs((b.get('zoom') or 0) - (a.get('zoom') or 0)) > 1
        for a, b in camera)
    print(f'Camera discontinuity candidates: {camera_jumps}')
    print(f'Route events: {dict(Counter((r.get("operation"), r.get("status"), r.get("failure")) for r in events["route"]))}')
    for field in ('laneStatus', 'speedLimitStatus'):
        decisions = Counter(row[field] for row in nav if row.get(field) is not None)
        if decisions:
            print(f'{field}: {dict(decisions)}')
    print(f'Maneuver samples within 100 m: {sum(0 <= (r.get("maneuverMeters") or -1) <= 100 for r in nav)}. '
          f'Signal samples: {sum(bool(r.get("signal")) for r in nav)}. '
          f'Brake samples: {sum((r.get("brakes") or 0) > 0 for r in nav)}. '
          f'Lane samples: {sum(bool(r.get("lanes")) for r in nav)}. '
          f'Limit samples: {sum(bool(r.get("speedLimit")) for r in nav)}.')
    frames = events['frames']
    print(f'Frame batches: {len(frames)}, over 16.7 ms build or raster: '
          f'{sum(row["over16ms"] for row in frames)}/{sum(row["count"] for row in frames)}, '
          f'max frame span {max((row["maxSpanUs"] for row in frames), default=0) / 1000:.1f} ms')
    print(f'Dropped/decimated events: {info.get("droppedEvents", {})}')
    interactions = events.get('interaction', [])
    messages = events.get('user_message', [])
    bookmarks = events.get('diagnostic_bookmark', [])
    anomalies = events.get('anomaly', [])
    print(f'Interactions: {len(interactions)}, visible messages: {len(messages)}, '
          f'bookmarks: {len(bookmarks)}, automatic anomalies: {len(anomalies)}')
    if anomalies:
        print('Anomalies:')
        for row in anomalies:
            print(f"  {row['tUs'] / 1e6:8.3f}s {row.get('kind', '?')}: {row.get('reason', '?')}")
    significant = []
    for event_name in ('interaction', 'user_message', 'diagnostic_bookmark',
                       'anomaly', 'route', 'location_recovery',
                       'camera_presentation', 'screen_layout'):
        significant.extend((row['tUs'], event_name, row)
                           for row in events.get(event_name, []))
    significant.sort(key=lambda item: item[0])
    print('Chronological significant events:')
    for timestamp, event_name, row in significant[:80]:
        detail = (row.get('id') or row.get('kind') or row.get('status') or
                  row.get('phase') or row.get('reason') or '')
        print(f'  {timestamp / 1e6:8.3f}s {event_name}: {detail}')
    if len(significant) > 80:
        print(f'  … {len(significant) - 80} additional significant events')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('recording')
    report(parser.parse_args().recording)
