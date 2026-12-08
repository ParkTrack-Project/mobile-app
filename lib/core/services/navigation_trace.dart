typedef NavigationTraceSink =
    void Function(String event, Map<String, Object?> fields, bool sampled);

/// Disabled unless a local recording or replay explicitly installs a sink.
/// Callers construct event data only when there is a consumer.
abstract final class NavigationTrace {
  static NavigationTraceSink? sink;
}
