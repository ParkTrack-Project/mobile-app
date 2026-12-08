import 'dart:convert';
import 'dart:js_interop';
import 'dart:ui_web' as ui_web;

import 'package:flutter/foundation.dart' show setEquals;
import 'package:flutter/material.dart';
import 'package:web/web.dart' as web;
import 'package:yandex_mapkit/yandex_mapkit.dart';

import '../../../../core/utils/nav_math.dart';
import '../../../../core/services/navigation_trace.dart';
import '../../../../domain/models/zone.dart';
import 'parking_zone_layer.dart';
import 'web_map_types.dart';
import '../route_alternatives.dart';

@JS('parkTrackYandexMaps.create')
external void _createYandexMap(
  web.HTMLElement element,
  JSString locale,
  JSString theme,
  JSFunction cameraCallback,
  JSFunction zoneTapCallback,
  JSFunction mapTapCallback,
  JSFunction errorCallback,
  JSFunction headingCallback,
  JSFunction poseCallback,
);

@JS('parkTrackYandexMaps.update')
external void _updateYandexMap(JSString elementId, JSString stateJson);

@JS('parkTrackYandexMaps.updatePosition')
external void _updateYandexMapPosition(
  JSString elementId,
  JSString positionJson,
);

@JS('parkTrackYandexMaps.move')
external void _moveYandexMap(
  JSString elementId,
  JSNumber latitude,
  JSNumber longitude,
  JSNumber zoom,
);

@JS('parkTrackYandexMaps.setZoom')
external void _setYandexMapZoom(
  JSString elementId,
  JSNumber zoom,
  JSNumber durationMilliseconds,
);

@JS('parkTrackYandexMaps.retry')
external void _retryYandexMap(JSString elementId);

@JS('parkTrackYandexMaps.resetNorth')
external void _resetNorthYandexMap(JSString elementId);

@JS('parkTrackYandexMaps.requestHeading')
external void _requestYandexMapHeading(JSString elementId);

@JS('parkTrackYandexMaps.fitBounds')
external void _fitYandexMapBounds(
  JSString elementId,
  JSNumber south,
  JSNumber west,
  JSNumber north,
  JSNumber east,
  JSNumber azimuth,
  JSNumber top,
  JSNumber right,
  JSNumber bottom,
  JSNumber left,
);

@JS('parkTrackYandexMaps.focus')
external void _focusYandexMap(
  JSString elementId,
  JSNumber latitude,
  JSNumber longitude,
  JSNumber zoom,
  JSNumber top,
  JSNumber right,
  JSNumber bottom,
  JSNumber left,
);

@JS('parkTrackYandexMaps.follow')
external void _followYandexMap(
  JSString elementId,
  JSNumber latitude,
  JSNumber longitude,
  JSNumber zoom,
  JSNumber azimuth,
  JSNumber top,
  JSNumber right,
  JSNumber bottom,
  JSNumber left,
  JSNumber durationMilliseconds,
  JSNumber tiltDegrees,
);

@JS('parkTrackYandexMaps.setCamera')
external void _setYandexMapCamera(
  JSString elementId,
  JSNumber latitude,
  JSNumber longitude,
  JSNumber zoom,
  JSNumber azimuth,
  JSNumber top,
  JSNumber right,
  JSNumber bottom,
  JSNumber left,
);

@JS('parkTrackYandexMaps.destroy')
external void _destroyYandexMap(JSString elementId);

class WebMapView extends StatefulWidget {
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
  State<WebMapView> createState() => _WebMapViewState();
}

class _WebMapViewState extends State<WebMapView> {
  late final String _elementId =
      'parktrack-yandex-map-${identityHashCode(this)}';
  late final String _viewType = 'parktrack-yandex-map-view-$_elementId';
  web.ResizeObserver? _attachmentObserver;
  bool _created = false;
  List<Zone>? _serializedZonesSource;
  Set<int> _serializedCandidateIds = const {};
  int? _serializedSelectedZoneId;
  int? _serializedActiveRouteZoneId;
  Brightness? _serializedBrightness;
  List<Map<String, Object?>> _serializedZones = const [];
  List<Point>? _serializedRouteSource;
  List<List<double>>? _serializedRoute;
  List<RouteManeuverArrow>? _serializedManeuverSource;
  List<Map<String, Object>> _serializedManeuvers = const [];
  bool? _serializedManeuversDark;
  Map<int, Zone> _zonesById = const {};
  String? _lastStateJson;
  String? _lastPositionJson;
  final _alternativeGeometry = <RouteOption, List<List<double>>>{};

  @override
  void initState() {
    super.initState();
    ui_web.platformViewRegistry.registerViewFactory(_viewType, (_) {
      final element = web.HTMLDivElement()..id = _elementId;
      element.style
        ..position = 'relative'
        ..isolation = 'isolate'
        ..width = '100%'
        ..height = '100%'
        ..minWidth = '1px'
        ..minHeight = '1px';

      final observer = web.ResizeObserver(
        ((
              JSArray<web.ResizeObserverEntry> entries,
              web.ResizeObserver observer,
            ) {
              if (!element.isConnected || !mounted) return;
              final bounds = element.getBoundingClientRect();
              if (bounds.width <= 0 || bounds.height <= 0) return;
              observer.disconnect();
              _attachmentObserver = null;
              _initializeMap(element);
            })
            .toJS,
      );
      _attachmentObserver = observer;
      observer.observe(element);
      return element;
    });
  }

  @override
  void didUpdateWidget(covariant WebMapView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_created) return;
    if (_hasStructuralChanges(oldWidget)) {
      _updateMap();
    } else if (_hasPositionChanges(oldWidget)) {
      _updatePosition(oldWidget);
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_created) _updateMap();
  }

  bool _hasStructuralChanges(WebMapView oldWidget) {
    return oldWidget.trafficVisible != widget.trafficVisible ||
        !identical(oldWidget.alternativeRoutes, widget.alternativeRoutes) ||
        !identical(oldWidget.selectedRoute, widget.selectedRoute) ||
        oldWidget.alternativeColor != widget.alternativeColor ||
        !identical(oldWidget.zones, widget.zones) ||
        !setEquals(oldWidget.candidateIds, widget.candidateIds) ||
        oldWidget.selectedZoneId != widget.selectedZoneId ||
        oldWidget.activeRouteZoneId != widget.activeRouteZoneId ||
        !identical(oldWidget.previewLines, widget.previewLines) ||
        !identical(oldWidget.route, widget.route);
  }

  bool _hasPositionChanges(WebMapView oldWidget) {
    return oldWidget.navigationMarkerLights != widget.navigationMarkerLights ||
        oldWidget.userLatitude != widget.userLatitude ||
        oldWidget.userLongitude != widget.userLongitude ||
        oldWidget.userHeading != widget.userHeading ||
        oldWidget.userAccuracy != widget.userAccuracy ||
        oldWidget.navigationLatitude != widget.navigationLatitude ||
        oldWidget.navigationLongitude != widget.navigationLongitude ||
        oldWidget.navigationHeading != widget.navigationHeading ||
        oldWidget.navigationHeadingUp != widget.navigationHeadingUp ||
        oldWidget.navigationFollowing != widget.navigationFollowing ||
        !identical(oldWidget.navigationLines, widget.navigationLines) ||
        !identical(oldWidget.navigationLeadLines, widget.navigationLeadLines) ||
        !identical(oldWidget.navigationManeuvers, widget.navigationManeuvers) ||
        !identical(
          oldWidget.navigationMotionPath,
          widget.navigationMotionPath,
        ) ||
        !identical(
          oldWidget.navigationForecastPath,
          widget.navigationForecastPath,
        ) ||
        oldWidget.navigationForecastMs != widget.navigationForecastMs ||
        oldWidget.navigationFixId != widget.navigationFixId ||
        oldWidget.navigationBrakeIntensity != widget.navigationBrakeIntensity ||
        oldWidget.navigationHeadlightReach != widget.navigationHeadlightReach ||
        oldWidget.navigationCorrectionMs != widget.navigationCorrectionMs ||
        oldWidget.navigationJitterMeters != widget.navigationJitterMeters ||
        oldWidget.navigationBodyRoll != widget.navigationBodyRoll ||
        oldWidget.navigationSignal != widget.navigationSignal ||
        oldWidget.destinationLatitude != widget.destinationLatitude ||
        oldWidget.destinationLongitude != widget.destinationLongitude;
  }

  void _initializeMap(web.HTMLElement element) {
    if (_created) return;
    _created = true;
    widget.controller.moveHandler = (latitude, longitude, zoom) {
      _moveYandexMap(_elementId.toJS, latitude.toJS, longitude.toJS, zoom.toJS);
    };
    widget.controller.zoomHandler = (zoom, durationSeconds) {
      _setYandexMapZoom(
        _elementId.toJS,
        zoom.toJS,
        (durationSeconds * 1000).toJS,
      );
    };
    widget.controller.fitBoundsWithInsetsHandler =
        (south, west, north, east, azimuth, top, right, bottom, left) {
          _fitYandexMapBounds(
            _elementId.toJS,
            south.toJS,
            west.toJS,
            north.toJS,
            east.toJS,
            azimuth.toJS,
            top.toJS,
            right.toJS,
            bottom.toJS,
            left.toJS,
          );
        };
    widget.controller.focusHandler =
        (latitude, longitude, zoom, top, right, bottom, left) {
          _focusYandexMap(
            _elementId.toJS,
            latitude.toJS,
            longitude.toJS,
            zoom.toJS,
            top.toJS,
            right.toJS,
            bottom.toJS,
            left.toJS,
          );
        };
    widget.controller.followHandler =
        (
          latitude,
          longitude,
          zoom,
          azimuth,
          top,
          right,
          bottom,
          left,
          durationSeconds,
          tilt,
        ) {
          _followYandexMap(
            _elementId.toJS,
            latitude.toJS,
            longitude.toJS,
            zoom.toJS,
            azimuth.toJS,
            top.toJS,
            right.toJS,
            bottom.toJS,
            left.toJS,
            (durationSeconds * 1000).toJS,
            tilt.toJS,
          );
        };
    widget.controller.cameraHandler =
        (latitude, longitude, zoom, azimuth, top, right, bottom, left) {
          _setYandexMapCamera(
            _elementId.toJS,
            latitude.toJS,
            longitude.toJS,
            zoom.toJS,
            azimuth.toJS,
            top.toJS,
            right.toJS,
            bottom.toJS,
            left.toJS,
          );
        };
    widget.controller.retryHandler = () {
      _retryYandexMap(_elementId.toJS);
    };
    widget.controller.resetNorthHandler = () {
      _resetNorthYandexMap(_elementId.toJS);
    };
    widget.controller.requestHeadingHandler = () {
      _requestYandexMapHeading(_elementId.toJS);
    };

    final isDark = Theme.of(context).brightness == Brightness.dark;
    final locale = Localizations.localeOf(context).languageCode == 'ru'
        ? 'ru_RU'
        : 'en_RU';

    _createYandexMap(
      element,
      locale.toJS,
      (isDark ? 'dark' : 'light').toJS,
      ((JSString value) {
        final data = jsonDecode(value.toDart) as Map<String, dynamic>;
        final camera = WebMapCamera(
          latitude: (data['latitude'] as num).toDouble(),
          longitude: (data['longitude'] as num).toDouble(),
          zoom: (data['zoom'] as num).toDouble(),
          west: (data['west'] as num).toDouble(),
          south: (data['south'] as num).toDouble(),
          east: (data['east'] as num).toDouble(),
          north: (data['north'] as num).toDouble(),
          azimuth: (data['azimuth'] as num?)?.toDouble() ?? 0,
          cameraUpdateFinished: data['cameraUpdateFinished'] as bool? ?? true,
          userGesture: data['userGesture'] as bool? ?? false,
        );
        final firstCamera = !widget.controller.isReady;
        widget.controller.camera = camera;
        widget.onCameraChanged(camera);
        if (firstCamera) widget.onMapReady();
      }).toJS,
      ((JSNumber zoneId) {
        final zone = _zonesById[zoneId.toDartInt];
        if (zone != null) widget.onZoneTap(zone);
      }).toJS,
      ((JSNumber? longitude, JSNumber? latitude) {
        widget.onMapTap(
          longitude == null || latitude == null
              ? null
              : Point(
                  latitude: latitude.toDartDouble,
                  longitude: longitude.toDartDouble,
                ),
        );
      }).toJS,
      ((JSString error) {
        debugPrint('Yandex Maps Error: ${error.toDart}');
        widget.onError(error.toDart);
      }).toJS,
      ((JSNumber heading) => widget.onDeviceHeading?.call(
        heading.toDartDouble,
      )).toJS,
      ((JSString pose) {
        final data = jsonDecode(pose.toDart) as Map<String, dynamic>;
        NavigationTrace.sink?.call(
          data['kind'] == 'turnSignalLighting'
              ? 'turnSignalLighting'
              : 'visual',
          data,
          false,
        );
      }).toJS,
    );
    _updateMap();
  }

  void _updateMap() {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final locale = Localizations.localeOf(context).languageCode == 'ru'
        ? 'ru_RU'
        : 'en_RU';

    final position = _positionState();
    _alternativeGeometry.removeWhere(
      (option, _) => !widget.alternativeRoutes.contains(option),
    );
    final state = <String, Object?>{
      'theme': isDark ? 'dark' : 'light',
      'locale': locale,
      'trafficVisible': widget.trafficVisible,
      'zones': _zoneState(),
      'route': _routeState(),
      'alternativeColor': _cssColor(widget.alternativeColor),
      'alternatives': [
        for (final option in widget.alternativeRoutes)
          if (!identical(option, widget.selectedRoute))
            [
              identityHashCode(option),
              _alternativeGeometry.putIfAbsent(
                option,
                () => _mapCoordinates(option.prepared.points),
              ),
            ],
      ],
      'previewLines': _routeLineState(widget.previewLines, dark: isDark),
      'navigationLines': _routeLineState(widget.navigationLines, dark: isDark),
      'navigationLeadLines': _routeLineState(
        widget.navigationLeadLines,
        dark: isDark,
      ),
      'navigationManeuvers': _maneuverState(isDark),
      'navigationMapStyle': {
        'routeWidth': NavigationMapStyle.routeWidth,
        'routeOutlineWidth': NavigationMapStyle.routeOutlineWidth,
        'gradientLength': NavigationMapStyle.gradientLength,
        'arrowOutlineWidth': NavigationMapStyle.arrowOutlineWidth,
        'arrowFill': _cssColor(Color(NavigationMapStyle.arrowFill)),
      },
      'previewFallbackColor': _cssColor(
        Color(RouteTraffic.unknown.colorFor(dark: isDark)),
      ),
      'previewFallbackOutline': _cssColor(
        Color(RouteTraffic.unknown.outlineFor(dark: isDark)),
      ),
      ...position,
    };
    final stateJson = jsonEncode(state);
    if (stateJson == _lastStateJson) return;
    _lastStateJson = stateJson;
    _lastPositionJson = jsonEncode(position);
    _updateYandexMap(_elementId.toJS, stateJson.toJS);
  }

  void _updatePosition(WebMapView oldWidget) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final position = _positionState();
    final positionJson = jsonEncode(position);
    final moved = positionJson != _lastPositionJson;
    final linesChanged = !identical(
      oldWidget.navigationLines,
      widget.navigationLines,
    );
    final arrowsChanged = !identical(
      oldWidget.navigationManeuvers,
      widget.navigationManeuvers,
    );
    final leadChanged = !identical(
      oldWidget.navigationLeadLines,
      widget.navigationLeadLines,
    );
    if (!moved && !linesChanged && !arrowsChanged && !leadChanged) return;
    _lastPositionJson = positionJson;
    _lastStateJson = null;
    final payload = linesChanged || arrowsChanged || leadChanged
        ? jsonEncode({
            if (moved) ...position,
            if (linesChanged)
              'navigationLines': _routeLineState(
                widget.navigationLines,
                dark: isDark,
              ),
            if (arrowsChanged) 'navigationManeuvers': _maneuverState(isDark),
            if (leadChanged)
              'navigationLeadLines': _routeLineState(
                widget.navigationLeadLines,
                dark: isDark,
              ),
          })
        : positionJson;
    _updateYandexMapPosition(_elementId.toJS, payload.toJS);
  }

  Map<String, Object?> _positionState() => {
    'navigationDiagnosticEnabled': NavigationTrace.sink != null,
    'navigationMarkerLights': widget.navigationMarkerLights,
    'user': widget.userLatitude != null && widget.userLongitude != null
        ? [
            widget.userLatitude,
            widget.userLongitude,
            widget.userHeading != null &&
                    widget.userHeading!.isFinite &&
                    widget.userHeading! >= 0
                ? widget.userHeading
                : null,
            widget.userAccuracy != null &&
                    widget.userAccuracy!.isFinite &&
                    widget.userAccuracy! > 0
                ? widget.userAccuracy
                : null,
          ]
        : null,
    'navigation':
        widget.navigationLatitude != null && widget.navigationLongitude != null
        ? [
            widget.navigationLatitude,
            widget.navigationLongitude,
            widget.navigationHeading,
            widget.navigationHeadingUp,
          ]
        : null,
    'navigationMotionPath': _mapCoordinates(widget.navigationMotionPath),
    'navigationForecastPath': _mapCoordinates(widget.navigationForecastPath),
    'navigationForecastMs': widget.navigationForecastMs,
    'navigationFixId': widget.navigationFixId,
    'navigationBrakeIntensity': widget.navigationBrakeIntensity,
    'navigationHeadlightReach': widget.navigationHeadlightReach,
    'navigationCorrectionMs': widget.navigationCorrectionMs,
    'navigationJitterMeters': widget.navigationJitterMeters,
    'navigationBodyRoll': widget.navigationBodyRoll,
    'navigationSignal': switch (widget.navigationSignal) {
      final signal? => [signal.key, signal.side],
      _ => null,
    },
    'navigationFollowing': widget.navigationFollowing,
    'destination':
        widget.destinationLatitude != null &&
            widget.destinationLongitude != null
        ? [widget.destinationLatitude, widget.destinationLongitude]
        : null,
  };

  List<Map<String, Object>> _maneuverState(bool dark) {
    if (identical(_serializedManeuverSource, widget.navigationManeuvers) &&
        _serializedManeuversDark == dark) {
      return _serializedManeuvers;
    }
    _serializedManeuverSource = widget.navigationManeuvers;
    _serializedManeuversDark = dark;
    return _serializedManeuvers = [
      for (final maneuver in widget.navigationManeuvers)
        {
          'id': maneuver.id,
          'primary': maneuver.primary,
          'outlineColor': _cssColor(
            Color(maneuver.arrow.traffic.outlineFor(dark: dark)),
          ),
          'outline': _mapCoordinates([
            ...maneuver.arrow.outline,
            maneuver.arrow.outline.first,
          ]),
        },
    ];
  }

  List<Map<String, Object?>> _zoneState() {
    final brightness = Theme.of(context).brightness;
    if (identical(_serializedZonesSource, widget.zones) &&
        setEquals(_serializedCandidateIds, widget.candidateIds) &&
        _serializedSelectedZoneId == widget.selectedZoneId &&
        _serializedActiveRouteZoneId == widget.activeRouteZoneId &&
        _serializedBrightness == brightness) {
      return _serializedZones;
    }

    _serializedZonesSource = widget.zones;
    _serializedCandidateIds = Set.unmodifiable(widget.candidateIds);
    _serializedSelectedZoneId = widget.selectedZoneId;
    _serializedActiveRouteZoneId = widget.activeRouteZoneId;
    _serializedBrightness = brightness;
    _zonesById = {for (final zone in widget.zones) zone.zoneId: zone};
    final markerState = resolveParkingMarkerState(
      allIds: _zonesById.keys.toSet(),
      resultIds: widget.candidateIds,
      selectedId: widget.selectedZoneId,
    );
    _serializedZones = widget.zones
        .where(isParkingZoneRenderable)
        .map((zone) {
          final colors = parkingZoneColors(zone, brightness: brightness);
          final center = centroid(zone.geometry);
          final isCandidate = widget.candidateIds.contains(zone.zoneId);
          final isSelected = widget.selectedZoneId == zone.zoneId;
          final isDimmed = !markerState.activeIds.contains(zone.zoneId);
          final displayedColors = isDimmed ? colors.dimmed() : colors;
          final clusterFull = parkingClusterColor(0, brightness: brightness);
          final clusterOne = parkingClusterColor(1, brightness: brightness);
          final clusterFree = parkingClusterColor(3, brightness: brightness);
          final clusterUnknown = parkingUnavailableColor(
            brightness: brightness,
          );
          return <String, Object?>{
            'id': zone.zoneId,
            'type': zone.zoneType == ZoneType.parallel ? 'line' : 'polygon',
            'points': zone.geometry
                .map((point) => [point.latitude, point.longitude])
                .toList(growable: false),
            'fill': _cssColor(displayedColors.fill),
            'stroke': _cssColor(displayedColors.stroke),
            'freeCount': zone.selectedTimeFreeCount,
            'label': zone.selectedTimeFreeCount,
            'isActive': zone.isActive,
            'candidate': isCandidate,
            'active': widget.activeRouteZoneId == zone.zoneId || isSelected,
            'markerOpacity': isDimmed ? parkingCounterDimmedOpacity : 1.0,
            'markerTextColor': brightness == Brightness.dark
                ? '#09090b'
                : '#ffffff',
            'clusterFull': _cssColor(clusterFull),
            'clusterOne': _cssColor(clusterOne),
            'clusterFree': _cssColor(clusterFree),
            'clusterUnknown': _cssColor(clusterUnknown),
            'center': [center.latitude, center.longitude],
          };
        })
        .toList(growable: false);
    return _serializedZones;
  }

  String _cssColor(Color color) {
    final value = color.toARGB32();
    final alpha = (value >>> 24).toRadixString(16).padLeft(2, '0');
    final rgb = (value & 0xFFFFFF).toRadixString(16).padLeft(6, '0');
    return '#$rgb$alpha';
  }

  List<List<double>> _mapCoordinates(List<Point> points) => [
    for (final point in points) [point.longitude, point.latitude],
  ];

  List<List<Object>> _routeLineState(
    List<NavigationRouteLine> lines, {
    required bool dark,
  }) => [
    for (final line in lines)
      [
        _cssColor(Color(line.traffic.colorFor(dark: dark))),
        _cssColor(Color(line.traffic.outlineFor(dark: dark))),
        _mapCoordinates(line.points),
      ],
  ];

  List<List<double>>? _routeState() {
    if (identical(_serializedRouteSource, widget.route)) {
      return _serializedRoute;
    }
    _serializedRouteSource = widget.route;
    _serializedRoute = widget.route
        ?.map((point) => [point.latitude, point.longitude])
        .toList(growable: false);
    return _serializedRoute;
  }

  @override
  void dispose() {
    _attachmentObserver?.disconnect();
    _attachmentObserver = null;
    if (_created) _destroyYandexMap(_elementId.toJS);
    widget.controller.clear();
    _zonesById = const {};
    _lastStateJson = null;
    _lastPositionJson = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => HtmlElementView(viewType: _viewType);
}
