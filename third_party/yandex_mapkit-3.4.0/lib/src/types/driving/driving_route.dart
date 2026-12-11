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

  /// Section starts with actionable annotations, as edge index plus offset.
  final List<double> maneuverPositions;
  final bool hasTolls;
  final bool hasFerries;
  final bool hasUnpavedRoads;

  /// Geometry edge index of the first driving maneuver, if it is a U-turn.
  final int? firstUTurnIndex;

  /// Position from the start (0) to end (1) of the edge at [firstUTurnIndex].
  final double firstUTurnSegmentOffset;

  /// Whether to turn right during the U-turn, when MapKit supplies the direction.
  final bool? firstUTurnRight;

  /// Outgoing road names keyed by geometry edge index plus segment offset.
  final Map<double, String> outgoingStreetNames;
  /// Lane signs and their associated maneuvers, indexed along [geometry].
  final List<dynamic> routeLaneSigns;

  const DrivingRoute._(
    this.geometry,
    this.metadata,
    this.jamTypes,
    this.maneuverPositions,
    this.firstUTurnIndex,
    this.firstUTurnSegmentOffset,
    this.firstUTurnRight,
    this.outgoingStreetNames,
    this.routeLaneSigns,
    this.hasTolls,
    this.hasFerries,
    this.hasUnpavedRoads,
  );

  factory DrivingRoute._fromJson(Map<dynamic, dynamic> json) {
    return DrivingRoute._(
      Polyline._fromJson(json['polyline']).points,
      DrivingSectionMetadata._fromJson(json['metadata']),
      List<String>.unmodifiable(json['jamTypes'] as List? ?? const []),
      List<double>.unmodifiable(
        (json['maneuverPositions'] as List? ?? const [])
            .whereType<num>()
            .map((position) => position.toDouble()),
      ),
      json['firstUTurnIndex'] as int?,
      (json['firstUTurnSegmentOffset'] as num?)?.toDouble() ?? 0,
      json['firstUTurnRight'] as bool?,
      Map.unmodifiable({
        for (final entry
            in (json['outgoingStreetNames'] as Map? ?? const {}).entries)
          if (entry.key is num && entry.value is String)
            (entry.key as num).toDouble(): entry.value as String,
      }),
      List.unmodifiable(json['routeLaneSigns'] as List? ?? const []),
      json['hasTolls'] == true,
      json['hasFerries'] == true,
      json['hasUnpavedRoads'] == true,
    );
  }

  @override
  List<Object?> get props => [
        geometry,
        metadata,
        jamTypes,
        maneuverPositions,
        firstUTurnIndex,
        firstUTurnSegmentOffset,
        firstUTurnRight,
        outgoingStreetNames,
        routeLaneSigns,
        hasTolls,
        hasFerries,
        hasUnpavedRoads,
      ];

  @override
  bool get stringify => true;
}
