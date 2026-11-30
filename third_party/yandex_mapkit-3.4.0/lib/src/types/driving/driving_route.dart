part of yandex_mapkit;

/// Driving route.
/// A route consists of multiple sections
/// Each section has a corresponding annotation that describes the action at the beginning of the section.
class DrivingRoute extends Equatable {
  /// Route geometry.
  final List<Point> geometry;

  /// The route metadata.
  final DrivingSectionMetadata metadata;

  /// One traffic level per edge of [geometry], when the platform provides it.
  final List<String> jamTypes;

  const DrivingRoute._(this.geometry, this.metadata, this.jamTypes);

  factory DrivingRoute._fromJson(Map<dynamic, dynamic> json) {
    return DrivingRoute._(
      Polyline._fromJson(json['polyline']).points,
      DrivingSectionMetadata._fromJson(json['metadata']),
      List<String>.unmodifiable(json['jamTypes'] as List? ?? const []),
    );
  }

  @override
  List<Object> get props => <Object>[geometry, metadata, jamTypes];

  @override
  bool get stringify => true;
}
