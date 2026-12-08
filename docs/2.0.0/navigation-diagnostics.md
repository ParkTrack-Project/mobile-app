# Navigation diagnostics

Diagnostics is retained in debug and production builds. It is hidden from the
Settings list: hold the application version label continuously for three
seconds to open it. Recording remains explicitly opt-in; it starts only when
you tap **Start recording**.

Build the field APK with the installed JDK 17, the repository release signing
configuration, and the pinned Flutter SDK.

```sh
flutter build apk --release --target-platform android-arm64 \
  --dart-define=NAVIGATION_DIAGNOSTICS=true \
  --dart-define=GIT_COMMIT="$(git rev-parse --short HEAD)"
```

1. Open Settings, hold the version label for three seconds, and start recording
   before requesting the route.
2. Leave Settings and complete the trip. The red dot indicates recording.
   The bookmark icon beside it adds a timestamped diagnostic moment without
   collecting touch, clipboard, password, or authentication data.
3. Return to Diagnostics, stop recording, and use **Save ZIP** or **Share ZIP**.
   Android opens the document picker or system share sheet. Web downloads a file.
   The ZIP contains precise locations and route geometry. Choose who receives it.
4. Open the ZIP on a computer or run:

   ```sh
   python3 tools/navigation_diagnostics/analyze.py /path/to/recording.zip
   ```

The manifest describes the build and trip. Events use monotonic elapsed
microseconds in `tUs`, with provider timestamps and reception times stored
separately. Schema version 2 adds an initial application-state snapshot,
semantic interactions, visible-message transitions, screen-space layout
samples, bookmarks, recovery decisions, and lightweight anomaly markers;
version 1 archives remain readable. Visual rows are sampled. Frame counts report Flutter build/raster
timings and do not measure independently rendered native or WebGL map frames.
After a process exit, the saved trip is recoverable through the last flushed
complete event. Browser data is local to the origin and subject to browser
storage quotas and eviction. Sessions stop at a storage limit.

Replay the same archive on both implementations:

```sh
PARKTRACK_REPLAY=/absolute/recording.zip PARKTRACK_REPLAY_OUTPUT=/tmp/candidate.jsonl \
  flutter test test/navigation_trip_replay_test.dart
```

Use the same archive and command with a different output file on the other
branch, then compare the JSON Lines with `diff -u`. By default replay advances
a virtual clock without waiting for wall time. Use `PARKTRACK_REPLAY_RATE=1`
for original timing or `PARKTRACK_REPLAY_RATE=8` for accelerated wall-time replay.
`PARKTRACK_REPLAY_START` and `PARKTRACK_REPLAY_END` select elapsed seconds.
Earlier events warm up the processing state before the start time.
The harness injects location measurements and provider availability into the
production arbiter. It loads recorded geometry, traffic and maneuver positions
and returns recorded recalculation outcomes at their original offsets when
the production pipeline requests a recalculation. Older archives without a
route change reason replay each installed route as a guidance start.
The harness has no live location, routing or map-renderer connections.

Android exposes provider identities. Browsers expose a single position stream
and cannot verify which hardware or network produced a given fix. A recording
is evidence of what the device measured and the app did. Field validation needs
separate ground truth, a controlled trip, and optimized device profiling.
