import 'package:flutter/material.dart';
import 'package:yandex_mapkit/yandex_mapkit.dart';

import '../../../../core/utils/nav_math.dart';
import '../../../../domain/models/zone.dart';
import 'web_map_types.dart';

class WebMapView extends StatelessWidget {
  const WebMapView({
    super.key,
    required this.controller,
    required this.zones,
    required this.candidateIds,
    this.selectedZoneId,
    required this.onZoneTap,
    required this.onMapTap,
    required this.onCameraChanged,
    required this.onMapReady,
    required this.onError,
    this.route,
    this.activeRouteZoneId,
    this.userLatitude,
    this.userLongitude,
    this.userHeading,
    this.userAccuracy,
    this.navigationLatitude,
    this.navigationLongitude,
    this.navigationHeading,
    this.navigationHeadingUp = false,
    this.navigationLines = const [],
    this.navigationManeuver = const [],
    this.navigationMotionPath = const [],
    this.onDeviceHeading,
    this.destinationLatitude,
    this.destinationLongitude,
  });

  final WebMapController controller;
  final List<Zone> zones;
  final Set<int> candidateIds;
  final int? selectedZoneId;
  final void Function(Zone zone) onZoneTap;
  final VoidCallback onMapTap;
  final void Function(WebMapCamera camera) onCameraChanged;
  final VoidCallback onMapReady;
  final void Function(Object error) onError;
  final List<Point>? route;
  final int? activeRouteZoneId;
  final double? userLatitude;
  final double? userLongitude;
  final double? userHeading;
  final double? userAccuracy;
  final double? navigationLatitude;
  final double? navigationLongitude;
  final double? navigationHeading;
  final bool navigationHeadingUp;
  final List<NavigationRouteLine> navigationLines;
  final List<List<Point>> navigationManeuver;
  final List<Point> navigationMotionPath;
  final ValueChanged<double>? onDeviceHeading;
  final double? destinationLatitude;
  final double? destinationLongitude;

  @override
  Widget build(BuildContext context) => const SizedBox.expand();
}
