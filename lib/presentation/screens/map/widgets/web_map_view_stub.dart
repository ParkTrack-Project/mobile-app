import 'package:flutter/material.dart';
import 'package:yandex_mapkit/yandex_mapkit.dart';

import '../../../../core/utils/nav_math.dart';
import '../../../../domain/models/zone.dart';
import 'web_map_types.dart';
import '../route_alternatives.dart';

class WebMapView extends StatelessWidget {
  const WebMapView({
    super.key,
    required this.controller,
    this.trafficVisible = false,
    this.navigationMarkerLights = true,
    this.alternativeRoutes = const [],
    this.selectedRoute,
    this.alternativeColor = Colors.grey,
    required this.zones,
    required this.candidateIds,
    this.selectedZoneId,
    required this.onZoneTap,
    required this.onMapTap,
    required this.onCameraChanged,
    required this.onMapReady,
    required this.onError,
    this.route,
    this.previewLines = const [],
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
    this.navigationLeadLines = const [],
    this.navigationFollowing = false,
    this.navigationManeuvers = const [],
    this.navigationMotionPath = const [],
    this.navigationForecastPath = const [],
    this.navigationForecastMs = 0,
    this.navigationFixId,
    this.navigationBrakeIntensity = 0,
    this.navigationHeadlightReach = 1,
    this.navigationCorrectionMs = 280,
    this.navigationJitterMeters = 0,
    this.navigationBodyRoll = 0,
    this.navigationSignal,
    this.onDeviceHeading,
    this.destinationLatitude,
    this.destinationLongitude,
  });

  final WebMapController controller;
  final bool trafficVisible;
  final bool navigationMarkerLights;
  final List<RouteOption> alternativeRoutes;
  final RouteOption? selectedRoute;
  final Color alternativeColor;
  final List<Zone> zones;
  final Set<int> candidateIds;
  final int? selectedZoneId;
  final void Function(Zone zone) onZoneTap;
  final ValueChanged<Point?> onMapTap;
  final void Function(WebMapCamera camera) onCameraChanged;
  final VoidCallback onMapReady;
  final void Function(Object error) onError;
  final List<Point>? route;
  final List<NavigationRouteLine> previewLines;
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
  final List<NavigationRouteLine> navigationLeadLines;
  final bool navigationFollowing;
  final List<RouteManeuverArrow> navigationManeuvers;
  final List<Point> navigationMotionPath;
  final List<Point> navigationForecastPath;
  final int navigationForecastMs;
  final int? navigationFixId;
  final double navigationBrakeIntensity;
  final double navigationHeadlightReach;
  final int navigationCorrectionMs;
  final double navigationJitterMeters;
  final double navigationBodyRoll;
  final ({String key, String side})? navigationSignal;
  final ValueChanged<double>? onDeviceHeading;
  final double? destinationLatitude;
  final double? destinationLongitude;

  @override
  Widget build(BuildContext context) => const SizedBox.expand();
}
