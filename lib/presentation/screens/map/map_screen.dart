import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';
import 'package:flutter/foundation.dart'
    show
        TargetPlatform,
        defaultTargetPlatform,
        kDebugMode,
        kIsWeb,
        listEquals,
        mapEquals,
        setEquals,
        visibleForTesting;
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart' show Ticker;
import 'package:flutter/services.dart'
    show Clipboard, ClipboardData, PlatformException;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:geolocator/geolocator.dart';
import 'package:go_router/go_router.dart' hide RouteMatch;
import 'package:pointer_interceptor/pointer_interceptor.dart';
import 'package:yandex_mapkit/yandex_mapkit.dart';
import '../../../core/utils/adaptive_navigation_zoom.dart';
import '../../providers/zones_provider.dart';
import '../../../domain/models/route_result.dart';
import '../../../domain/models/zone.dart';
import '../../providers/filters_provider.dart';
import '../../providers/app_providers.dart';
import '../../providers/parking_search_provider.dart';
import '../../providers/routing_provider.dart';
import '../../providers/navigation_provider.dart';
import '../profile/navigation_diagnostics_screen.dart';
import '../../providers/settings_provider.dart';
import '../../providers/voice_guidance.dart';
import '../../providers/time_selector_provider.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/utils/adaptive_navigation_tilt.dart';
import '../../../core/network/api_exception.dart';
import '../../../core/utils/navigation_deeplink.dart';
import '../../../core/utils/navigation_camera_motion.dart';
import '../../../core/utils/navigation_visual_motion.dart';
import '../../../core/services/navigation_trace.dart';
import '../../../core/utils/maneuver_signal.dart';
import '../../../core/utils/nav_math.dart';
import '../../../core/utils/navigation_body_roll.dart';
import '../../../core/utils/app_share.dart';
import '../../../core/utils/error_snackbar.dart';
import '../../../core/localization/app_localizations.dart';
import '../../../core/services/android_heading_source.dart';
import '../../../core/services/preferred_location_service.dart';
import '../../../core/services/yandex_web_route.dart';
import 'my_location_camera_state.dart';
import 'route_camera.dart';
import 'route_alternatives.dart';
import 'widgets/candidates_sheet.dart';
import 'widgets/destination_marker.dart';
import 'widgets/external_navigation_alert.dart';
import 'widgets/location_follow_icon.dart';
import 'widgets/map_bottom_panel_switcher.dart';
import 'widgets/navigation_map_scaffold.dart';
import 'widgets/map_compass_button.dart';
import 'widgets/navigation_marker.dart';
import 'widgets/navigation_overlay.dart'
    show NavigationTurnCard, NavigationBottomBar, NavigationSpeed;
import 'widgets/wifi_location_hint.dart';
import 'widgets/parking_zone_layer.dart';
import 'widgets/parking_result_formatter.dart';
import 'widgets/time_selector_widget.dart';
import 'widgets/user_location_marker.dart';
import 'widgets/web_map_view.dart';
import 'widgets/web_map_types.dart';
import 'widgets/parking_card_sheet.dart';
import 'widgets/route_selection_panel.dart';
import 'widgets/route_calculation_indicator.dart';
import 'widgets/pwa_install_guide.dart';

const double _minMapZoom = 3;
const double _maxMapZoom = 21;
const double _myLocationZoom = 17;
const int _maneuverZoomStepsPerLevel = kIsWeb ? 8 : 32;
const double _tapZoomStep = 1;
const double _holdZoomStep = 0.224;
const double _tapZoomDurationSeconds = 0.18;
const double _holdZoomDurationSeconds = 0.05;
const Duration _userLocationMoveDuration = Duration(milliseconds: 950);
const Duration _userLocationFreshnessDuration = Duration(seconds: 20);
const Duration _locationRetryInitialDelay = Duration(seconds: 2);
const Duration _locationRetryMaxDelay = Duration(seconds: 30);
const double userLocationAccuracyCircleThresholdMeters = 20;

@visibleForTesting
double nextQueuedMapZoom({
  required double currentZoom,
  required double? queuedZoom,
  required double delta,
  double minimumZoom = _minMapZoom,
  double maximumZoom = _maxMapZoom,
}) => ((queuedZoom ?? currentZoom) + delta)
    .clamp(minimumZoom, maximumZoom)
    .toDouble();

enum UserLocationFreshness { current, stale }

@visibleForTesting
double userLocationMarkerOpacity(UserLocationFreshness freshness) =>
    freshness == UserLocationFreshness.current ? 1 : 0.6;

@visibleForTesting
bool shouldShowUserLocationAccuracyCircle({
  required double accuracy,
  required UserLocationFreshness freshness,
}) =>
    freshness == UserLocationFreshness.current &&
    accuracy.isFinite &&
    accuracy > userLocationAccuracyCircleThresholdMeters;

@visibleForTesting
bool isUserPositionFresh(Position position, DateTime now) {
  final age = now.difference(position.timestamp);
  return !age.isNegative && age <= _userLocationFreshnessDuration;
}

@visibleForTesting
bool isMapNorthUp(double azimuth, {double tolerance = 1.0}) {
  if (!azimuth.isFinite) return false;
  final normalized = ((azimuth % 360) + 360) % 360;
  return math.min(normalized, 360 - normalized) <= tolerance;
}

@visibleForTesting
Point interpolateMapPoint(Point from, Point to, double t) {
  final clamped = t.clamp(0.0, 1.0);
  final longitudeDelta = shortestLongitudeDelta(from.longitude, to.longitude);
  return Point(
    latitude: from.latitude + (to.latitude - from.latitude) * clamped,
    longitude: normalizeLongitude(from.longitude + longitudeDelta * clamped),
  );
}

@visibleForTesting
double shortestLongitudeDelta(double from, double to) {
  final normalizedFrom = normalizeLongitude(from);
  final normalizedTo = normalizeLongitude(to);
  var delta = normalizedTo - normalizedFrom;
  if (delta > 180) delta -= 360;
  if (delta < -180) delta += 360;
  return delta;
}

@visibleForTesting
double normalizeLongitude(double longitude) {
  if (!longitude.isFinite) return longitude;
  return ((longitude + 180) % 360 + 360) % 360 - 180;
}

@visibleForTesting
double resolveZoomControlsBottom({
  required double viewportHeight,
  required double mapControlsBottom,
}) {
  const zoomControlsHeight = 105.0;
  const lowerControlsHeight = 52.0;
  const controlsGap = 10.0;
  final centeredBottom = viewportHeight / 2 - zoomControlsHeight / 2;
  return math.max(
    centeredBottom,
    mapControlsBottom + lowerControlsHeight + controlsGap,
  );
}

@visibleForTesting
bool shouldShowZoomControls({
  required double viewportHeight,
  required double mapControlsBottom,
}) => viewportHeight - mapControlsBottom >= 280;

@visibleForTesting
bool shouldShowLowerMapControls({
  required double viewportHeight,
  required double mapControlsBottom,
  bool forceVisible = false,
}) {
  if (forceVisible) return true;
  const controlHeight = 52.0;
  const minimumTop = 112.0;
  final controlTop = viewportHeight - mapControlsBottom - controlHeight;
  return controlTop >= minimumTop;
}

@visibleForTesting
double resolveMapControlsBottom({
  required double mapPanelHeight,
  double mapPanelBottom = 0,
  required bool parkingFabVisible,
  bool panelVisible = false,
}) {
  const controlsGap = 12.0;
  if (parkingFabVisible) return 82.0;
  if (panelVisible) return mapPanelBottom + mapPanelHeight + controlsGap;
  return controlsGap;
}

@visibleForTesting
bool shouldIgnoreMapBackgroundTap({
  required DateTime? lastZoneTapAt,
  required DateTime now,
}) {
  if (lastZoneTapAt == null) return false;
  final elapsed = now.difference(lastZoneTapAt);
  return !elapsed.isNegative && elapsed < const Duration(milliseconds: 200);
}

@visibleForTesting
bool shouldDismissParkingDetailsForDestination({
  required Destination? destination,
  required bool hasStandaloneParkingDetails,
}) => destination != null && hasStandaloneParkingDetails;

@visibleForTesting
Point? resolveRoutePreviewTarget({
  required ActiveRoute route,
  required Iterable<Zone> zones,
  required Destination? destination,
}) {
  if (route.selectedZoneId == destinationRouteZoneId && destination != null) {
    return Point(
      latitude: destination.latitude,
      longitude: destination.longitude,
    );
  }
  final matchingZones = zones.where(
    (zone) => zone.zoneId == route.selectedZoneId && zone.geometry.isNotEmpty,
  );
  if (matchingZones.isNotEmpty) {
    return centroid(matchingZones.first.geometry);
  }
  final selectedCandidates = route.candidates.where(
    (candidate) => candidate.zoneId == route.selectedZoneId,
  );
  final candidate =
      selectedCandidates.firstOrNull ?? route.candidates.firstOrNull;
  return candidate?.routePolyline?.lastOrNull ??
      route.routePolyline?.lastOrNull;
}

class MapScreen extends ConsumerStatefulWidget {
  const MapScreen({
    super.key,
    this.initialParkingId,
    this.initialRouteId,
    this.searchQuery,
    this.initialDestination,
  });

  final int? initialParkingId;
  final int? initialRouteId;
  final String? searchQuery;
  final Destination? initialDestination;

  @override
  ConsumerState<MapScreen> createState() => _MapScreenState();
}

class _MapScreenState extends ConsumerState<MapScreen>
    with WidgetsBindingObserver, TickerProviderStateMixin {
  YandexMapController? _mapController;
  final WebMapController _webMapController = WebMapController();
  bool _webMapReady = false;
  Timer? _debounce;
  Timer? _timeDebounce;
  final ValueNotifier<double> _compassAzimuth = ValueNotifier(0);
  Position? _userPosition;
  Point? _displayedUserPoint;
  AnimationController? _userLocationAnimation;
  int _displayedLocationRecoveryRevision = 0;
  Point? _userLocationAnimationStart;
  Point? _userLocationAnimationEnd;
  UserLocationFreshness _userLocationFreshness = UserLocationFreshness.stale;
  StreamSubscription<Position>? _userPositionSubscription;
  StreamSubscription<double>? _headingSubscription;
  Timer? _userLocationStaleTimer;
  Timer? _locationRetryTimer;
  int _locationTrackingGeneration = 0;
  int _locationRetryAttempt = 0;
  DateTime? _lastLiveLocationAt;
  static const _compassUpdateInterval = Duration(milliseconds: 100);
  static const _compassAnimationSeconds = 0.1;
  final _compassHeadingFilter = CompassHeadingFilter();
  Timer? _compassHeadingTimer;
  double? _deviceHeading;
  bool _navigationFollowing = true;
  final _navigationZoom = AdaptiveNavigationZoom();
  bool _navigationHeadingUp = true;
  Timer? _navigationFollowTimer;
  Timer? _navigationCameraTransition;
  bool _navigationFrameScheduled = false;
  AnimationController? _navigationMarkerAnimation;
  NavigationPoseMotion? _navigationPoseMotion;
  NavigationMotionPolicy _navigationMotionPolicy = NavigationMotionPolicy.snap;
  RouteMatch? _navigationTailStart;
  List<NavigationRouteLine> _navigationTailLines = const [];
  List<NavigationRouteLine> _navigationLeadLines = const [];
  final Stopwatch _navigationCameraClock = Stopwatch()..start();
  int _lastNativeTraceMs = -250;
  int _skippedNativeTraceFrames = 0;
  bool _navigationFollowMovePending = false;
  Ticker? _navigationCameraTicker;
  Duration _lastCameraFrame = Duration.zero;
  NavigationCameraPose? _displayedNavigationCamera;
  final _cameraTraceClock = Stopwatch()..start();
  NavigationCameraPose? _reportedCameraTarget;
  int _lastCameraTraceMs = -500;
  bool _navigationVisualSuspended = false;
  NavigationPose? _navigationPose;
  Point? get _navigationMarkerPoint => _navigationPose?.point;
  AnimationController? _navigationHeadingAnimation;
  double? _navigationHeadingTarget;
  final _navigationRollEstimator = NavigationBodyRoll();
  double _navigationBodyRoll = 0;
  Timer? _navigationRollExpiry;
  Timer? _nativeSignalBlink;
  List<Point> _navigationMotionPath = const [];
  YandexRoute? _lastRequestedRoute;
  List<RouteOption> _requestedOptions = const [];
  List<RouteOption> _previewOptions = const [];
  RouteOption? _selectedPreview;
  final _acceptedTollOptions = <int>{};
  bool _confirmingTolls = false;
  DateTime? _previewOptionsAt;
  bool _activeAlternativesOpen = false;
  Zone? _routeParkingPreview;
  Point? _parkingOptionsTarget;
  bool _confirmingParkingReplacement = false;
  bool _activeAlternativesLoading = false;
  AppFailure? _activeAlternativesFailure;
  List<RouteOption> _activeOptions = const [];
  RouteOption? _selectedActiveOption;
  DateTime? _activeOptionsAt;
  int _alternativesGeneration = 0;
  YandexWebRouteCancellation? _optionsCancellation;
  DrivingSession? _optionsDrivingSession;
  List<RouteTraffic> _previewTraffic = const [];
  List<double> _previewManeuvers = const [];
  List<NavigationRouteLine> _previewLines = const [];
  YandexRoute? _previewMetadata;

  Point? _lastCameraTarget;
  double _currentZoom = 14;
  double _maneuverCameraZoom = 14;
  int get _maneuverZoomStep =>
      (_maneuverCameraZoom * _maneuverZoomStepsPerLevel).round();
  int _nativeManeuverGeometryGeneration = 0;
  bool _maneuversVisible = false;
  Object? _initialNativeManeuverCamera;
  bool _maneuverSpanSamplePending = false;
  bool _maneuverSpanNeedsSample = false;
  double _nativeManeuverScaleCorrection = 1;
  double _currentAzimuth = 0;
  double _currentTilt = 0;
  final _navigationTilt = AdaptiveNavigationTilt();
  bool _showCompass = false;
  bool? _locationSettingsDisabled;
  MyLocationCameraMode _myLocationCameraMode = MyLocationCameraMode.free;
  double? _queuedZoomTarget;
  double? _followingZoomTarget;
  double _queuedZoomDurationSeconds = _tapZoomDurationSeconds;
  bool _zoomMoveInFlight = false;
  int _zoomMoveGeneration = 0;
  int _parkingFocusGeneration = 0;
  int _routeFitGeneration = 0;
  final ValueNotifier<int> _dynamicMapRevision = ValueNotifier(0);
  final ValueNotifier<int> _webManeuversRevision = ValueNotifier(0);
  String? _lastZoneFetchBbox;
  String? _zoneFetchInFlightBbox;
  PlacemarkIcon? _destinationPinIcon;
  PlacemarkIcon? _darkDestinationPinIcon;
  PlacemarkIcon? _navigationModel;
  PlacemarkIcon? _unlitNavigationModel;
  PlacemarkIcon? _managedUserLocationIcon;
  double? _userLocationMarkerDpr;
  bool _markerBitmapsLoading = false;
  Future<void>? _markerBitmapsFuture;

  bool _parkingDetailsLoading = false;
  final _acceptedParkingPrices = <int, int>{};
  ({int zoneId, Point point})? _arrivedParkingMarker;
  int _parkingDetailsGeneration = 0;
  Zone? _standaloneSelectedZone;
  final Map<int, Zone> _resultZonesById = {};
  String? _preparedResultSignature;
  double _searchPanelHeight = 360;
  double _detailsPanelHeight = 300;
  double _routePreviewPanelHeight = 260;
  double _destinationPanelHeight = 168;
  double _navigationPanelHeight = 86;
  double _navigationHeaderHeight = 70;
  Brightness? _requestedMarkerBrightness;

  Map<int, Uint8List> _zoneLabelCache = {};
  Map<int, Zone> _zonesById = {};
  final Map<({int? count, int color, int textColor}), Future<Uint8List>>
  _zoneBitmapCache = {};
  Map<int, ({int? count, int color, int textColor})> _zoneStylesById = {};
  int _bitmapGeneration = 0;
  List<Point>? _routePolyline;
  double _routeDurationSeconds = 0;
  double _routeDistanceMeters = 0;
  int? _activeRouteZoneId;
  DrivingSession? _drivingSession;
  bool _routeBuilding = false;
  bool _parkingLocationLoading = false;
  bool _navBuilding = false;
  String? _lastShownZonesErrorSignature;
  DateTime? _lastZoneTapAt;

  List<Zone>? _cachedMapZones;
  Set<int> _cachedCandidateIds = const {};
  Set<int>? _cachedTappableZoneIds;
  int? _cachedSelectedZoneId;
  Brightness? _cachedZoneObjectBrightness;
  List<MapObject> _cachedZoneObjects = const [];
  Map<int, Uint8List>? _cachedLabelBitmaps;
  List<MapObject>? _cachedZoneLabels;
  Brightness? _cachedZoneLabelBrightness;
  List<Zone>? _cachedClusteringZones;
  double? _cachedClusteringZoom;
  ParkingClusteringResult? _cachedClustering;
  final Map<ParkingClusterBitmapKey, Uint8List> _clusterLabelCache = {};
  final Set<ParkingClusterBitmapKey> _clusterBitmapRequests = {};
  Set<int> _candidateIds = const {};
  List<Zone>? _cachedMergedZonesSource;
  Map<int, Zone> _cachedMergedResultZones = const {};
  List<int> _cachedMergedResultOrder = const [];
  List<Zone> _cachedMergedZones = const [];
  List<Zone>? _canonicalMapZones;
  ({
    List<MapObject> zones,
    List<MapObject> labels,
    List<Point>? preview,
    List<NavigationRouteLine>? previewLines,
    List<NavigationRouteLine>? route,
    List<RouteOption> alternatives,
    RouteOption? selected,
    int? highlight,
    bool dark,
  })?
  _cachedStaticMapInput;
  List<MapObject> _cachedStaticMapObjects = const [];
  ({
    PreparedRoute route,
    int maneuverIndex,
    int zoom,
    Point near,
    Size viewport,
  })?
  _cachedManeuverInput;
  List<RouteManeuverArrow> _cachedManeuvers = const [];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    if (!kIsWeb && defaultTargetPlatform != TargetPlatform.android) {
      unawaited(_loadNavigationModel());
    }

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (kIsWeb) _startLocationTracking();
      if (widget.initialDestination != null) {
        ref.read(routingProvider.notifier).reset();
        ref.read(destinationProvider.notifier).state =
            widget.initialDestination;
      } else if (widget.initialRouteId != null) {
        ref.read(routingProvider.notifier).loadRoute(widget.initialRouteId!);
      } else if (widget.initialParkingId != null) {
        _loadAndShowParking(widget.initialParkingId!);
      } else if (widget.searchQuery != null) {
        _performSearch(widget.searchQuery!);
      }
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final dpr = MediaQuery.devicePixelRatioOf(context);
    if (!_markerBitmapsLoading && _userLocationMarkerDpr != dpr) {
      _userLocationMarkerDpr = dpr;
      _markerBitmapsFuture = _loadMarkerBitmaps(dpr);
      unawaited(_markerBitmapsFuture);
    }
  }

  Future<void> _loadNavigationModel() async {
    try {
      final zoomLengths = await loadNavigationMarkerScale();
      if (!mounted) return;
      setState(() {
        _navigationModel = PlacemarkIcon.model(
          assetName: navigationMarkerAsset,
          zoomLengths: zoomLengths,
        );
        _unlitNavigationModel = PlacemarkIcon.model(
          assetName: unlitNavigationMarkerAsset,
          zoomLengths: zoomLengths,
        );
      });
    } catch (error, stackTrace) {
      debugPrint('Failed to prepare the navigation model: $error\n$stackTrace');
    }
  }

  Future<void> _loadMarkerBitmaps(double devicePixelRatio) async {
    _markerBitmapsLoading = true;
    try {
      final bitmaps = await Future.wait<Object>([
        buildDestinationPinBitmap(),
        buildUserLocationMarkerBitmaps(devicePixelRatio: devicePixelRatio),
        buildDestinationPinBitmap(dark: true),
      ]);
      if (!mounted) return;
      final destinationPinBytes = bitmaps[0] as Uint8List;
      final userLocationMarkerBitmaps = bitmaps[1] as UserLocationMarkerBitmaps;
      setState(() {
        PlacemarkIcon destinationPin(Uint8List bytes) => PlacemarkIcon.single(
          PlacemarkIconStyle(
            image: BitmapDescriptor.fromBytes(bytes),
            anchor: destinationMarkerAnchor,
            zIndex: 10,
            scale: destinationMarkerScale * devicePixelRatio,
          ),
        );
        _destinationPinIcon = destinationPin(destinationPinBytes);
        _darkDestinationPinIcon = destinationPin(bitmaps[2] as Uint8List);
        _managedUserLocationIcon = PlacemarkIcon.single(
          PlacemarkIconStyle(
            image: BitmapDescriptor.fromBytes(userLocationMarkerBitmaps.arrow),
            anchor: const Offset(0.5, 0.5),
            scale: userLocationMarkerBitmaps.scale,
            rotationType: RotationType.rotate,
          ),
        );
      });
    } catch (error, stackTrace) {
      debugPrint('Failed to prepare map marker bitmaps: $error\n$stackTrace');
    } finally {
      _markerBitmapsLoading = false;
    }
  }

  Future<void> _loadAndShowParking(int id) async {
    try {
      final repo = ref.read(zonesRepositoryProvider);
      final zone = await repo.getZoneDetails(id);
      if (!mounted) return;
      await _openParkingDetails(zone);
    } catch (e) {
      debugPrint('Failed to load deep-link zone $id: $e');
    }
  }

  Future<void> _focusDestination(
    Destination? destination, {
    bool animate = true,
  }) async {
    if (destination == null || _routeParkingPreview != null) return;
    _resetMyLocationCameraMode();
    if (kIsWeb) {
      _webMapController.move(destination.latitude, destination.longitude, 15);
      return;
    }
    await _mapController?.moveCamera(
      CameraUpdate.newCameraPosition(
        CameraPosition(
          target: Point(
            latitude: destination.latitude,
            longitude: destination.longitude,
          ),
          zoom: 15,
        ),
      ),
      animation: animate ? const MapAnimation(duration: 0.8) : null,
    );
  }

  void _performSearch(String query) {
    context.push('/search?q=${Uri.encodeComponent(query)}');
  }

  @override
  void dispose() {
    _cancelOptionsRequest();
    WidgetsBinding.instance.removeObserver(this);
    _debounce?.cancel();
    _timeDebounce?.cancel();
    _userLocationStaleTimer?.cancel();
    _locationRetryTimer?.cancel();
    _locationTrackingGeneration++;
    _userPositionSubscription?.cancel();
    _headingSubscription?.cancel();
    _compassHeadingTimer?.cancel();
    _userLocationAnimation?.dispose();
    _navigationFollowTimer?.cancel();
    _navigationCameraTransition?.cancel();
    _navigationRollExpiry?.cancel();
    _nativeSignalBlink?.cancel();
    _navigationCameraTicker?.dispose();
    _navigationMarkerAnimation?.dispose();
    _navigationHeadingAnimation?.dispose();
    _compassAzimuth.dispose();
    _dynamicMapRevision.dispose();
    _webManeuversRevision.dispose();
    _drivingSession?.close();
    super.dispose();
  }

  Future<void> _updateZoneBitmaps(
    List<Zone> zones, {
    Brightness brightness = Brightness.light,
  }) async {
    if (kIsWeb) return;
    _requestedMarkerBrightness = brightness;
    final styles = <int, ({int? count, int color, int textColor})>{};
    final textColor = brightness == Brightness.dark
        ? const Color(0xFF09090B)
        : Colors.white;
    for (final zone in zones) {
      if (zone.geometry.length < 3) continue;
      final color = zoneColor(zone, brightness: brightness);
      styles[zone.zoneId] = (
        count: zone.selectedTimeFreeCount,
        color: color.toARGB32(),
        textColor: textColor.toARGB32(),
      );
    }
    final same =
        styles.length == _zoneStylesById.length &&
        styles.entries.every(
          (entry) => _zoneStylesById[entry.key] == entry.value,
        );
    final generation = ++_bitmapGeneration;
    if (same) return;

    final usedStyles = styles.values.toSet();
    final bitmaps = <({int? count, int color, int textColor}), Uint8List>{};
    await Future.wait(
      usedStyles.map((style) async {
        final pending =
            _zoneBitmapCache.remove(style) ??
            buildCountBitmap(
              style.count,
              Color(style.color),
              textColor: Color(style.textColor),
            );
        _zoneBitmapCache[style] = pending;
        try {
          bitmaps[style] = await pending;
        } catch (_) {
          if (identical(_zoneBitmapCache[style], pending)) {
            _zoneBitmapCache.remove(style);
          }
          rethrow;
        }
      }),
    );
    while (_zoneBitmapCache.length > 256) {
      _zoneBitmapCache.remove(_zoneBitmapCache.keys.first);
    }
    if (!mounted || _bitmapGeneration != generation) return;
    setState(() {
      _zoneLabelCache = {
        for (final entry in styles.entries) entry.key: bitmaps[entry.value]!,
      };
      _zoneStylesById = styles;
    });
  }

  bool get _usesManagedAndroidLocation =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    NavigationTrace.sink?.call('interaction', {
      'id': state == AppLifecycleState.resumed
          ? 'application_resumed'
          : 'application_backgrounded',
      'screen': 'map',
      'action': state.name,
    }, false);
    final suspended =
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.detached;
    if (suspended || state == AppLifecycleState.resumed) {
      ref.read(rawZonesProvider.notifier).setForeground(!suspended);
    }
    if (suspended && !_navigationVisualSuspended) {
      _navigationVisualSuspended = true;
      _navigationMarkerAnimation?.stop();
      _navigationHeadingAnimation?.stop();
      _navigationHeadingTarget = null;
      _navigationPoseMotion = null;
      _navigationMotionPolicy = NavigationMotionPolicy.snap;
      final nav = ref.read(navigationProvider);
      if (nav != null) {
        _navigationPose = (
          point: nav.currentPosition,
          match: nav.isSnapped ? nav.routeMatch : null,
        );
      }
      _queueNavigationPoseUpdate();
    } else if (state == AppLifecycleState.resumed) {
      _navigationVisualSuspended = false;
    }
    if (suspended) {
      ref.read(rawZonesProvider.notifier).setForeground(false);
    }
  }

  void _startLocationTracking() {
    if (!mounted || _userPositionSubscription != null) return;
    final generation = ++_locationTrackingGeneration;
    _locationRetryTimer?.cancel();
    _locationRetryTimer = null;
    final service = ref.read(preferredLocationServiceProvider);
    _subscribeLocationStream(service, generation);
    unawaited(_restoreCachedUserPosition(service, generation));
  }

  Future<void> _restoreCachedUserPosition(
    PreferredLocationService service,
    int generation,
  ) async {
    try {
      final cached = await service.getLastKnownPosition();
      if (!mounted || generation != _locationTrackingGeneration) return;
      if (cached != null && _shouldApplyCachedUserPosition(cached)) {
        _applyUserPosition(cached, freshness: UserLocationFreshness.stale);
      }
    } catch (_) {
      // Cached lookup is best-effort; the displayed marker must stay as-is.
    }
  }

  bool _shouldApplyCachedUserPosition(Position position) {
    final current = _userPosition;
    if (current == null) return true;
    if (_userLocationFreshness == UserLocationFreshness.current) return false;
    return position.timestamp.isAfter(current.timestamp);
  }

  void _subscribeLocationStream(
    PreferredLocationService service,
    int generation,
  ) {
    if (!mounted || generation != _locationTrackingGeneration) return;
    _userPositionSubscription = service.watchCurrentPosition().listen(
      (position) {
        if (!mounted || generation != _locationTrackingGeneration) return;
        _locationRetryAttempt = 0;
        _applyUserPosition(
          position,
          freshness: isUserPositionFresh(position, DateTime.now())
              ? UserLocationFreshness.current
              : UserLocationFreshness.stale,
        );
      },
      onError: (Object error) {
        if (!mounted || generation != _locationTrackingGeneration) return;
        _markUserPositionStale();
        if (error is PermissionDeniedException ||
            error is LocationServiceDisabledException) {
          setState(() {
            _locationSettingsDisabled =
                error is LocationServiceDisabledException;
          });
        }
        unawaited(_userPositionSubscription?.cancel());
        _userPositionSubscription = null;
        if (error is PermissionDeniedException) return;
        _scheduleLocationRetry(generation);
      },
      onDone: () {
        if (!mounted || generation != _locationTrackingGeneration) return;
        _markUserPositionStale();
        _userPositionSubscription = null;
        _scheduleLocationRetry(generation);
      },
      cancelOnError: true,
    );
  }

  void _scheduleLocationRetry(int generation) {
    if (!mounted ||
        generation != _locationTrackingGeneration ||
        (_locationRetryTimer?.isActive ?? false)) {
      return;
    }
    final delay = _nextLocationRetryDelay();
    _locationRetryTimer = Timer(delay, () {
      if (!mounted || generation != _locationTrackingGeneration) return;
      _startLocationTracking();
    });
  }

  Duration _nextLocationRetryDelay() {
    final multiplier = 1 << math.min(_locationRetryAttempt, 4);
    final seconds = math.min(
      _locationRetryMaxDelay.inSeconds,
      _locationRetryInitialDelay.inSeconds * multiplier,
    );
    _locationRetryAttempt++;
    return Duration(seconds: seconds);
  }

  Future<void> _startAndroidHeadingTracking({bool restart = false}) async {
    if (!_usesManagedAndroidLocation ||
        (_headingSubscription != null && !restart)) {
      return;
    }
    await _headingSubscription?.cancel();
    _headingSubscription = ref
        .read(headingSourceProvider)
        .headings
        .listen(_onDeviceHeading, onError: (_) {});
  }

  void _onDeviceHeading(double heading) {
    if (!mounted || !_compassHeadingFilter.addSample(heading)) return;
    if (_deviceHeading == null) {
      _updateDeviceHeading(_compassHeadingFilter.advance()!);
      return;
    }
    _compassHeadingTimer ??= Timer.periodic(_compassUpdateInterval, (timer) {
      final heading = _compassHeadingFilter.advance();
      if (heading == null || !mounted) {
        timer.cancel();
        _compassHeadingTimer = null;
        return;
      }
      _updateDeviceHeading(heading);
    });
  }

  void _updateDeviceHeading(double heading) {
    _deviceHeading = heading;
    final nav = ref.read(navigationProvider);
    if (nav?.hasMoved == true) return;
    if (kIsWeb) {
      setState(() {});
    } else {
      if (nav != null) _animateNavigationHeading(_navigationHeading(nav));
      _dynamicMapRevision.value++;
    }
    if (nav == null) {
      _scheduleFollowingCamera(durationSeconds: _compassAnimationSeconds);
    } else if (_navigationHeadingUp) {
      _scheduleNavigationCamera(seconds: _compassAnimationSeconds);
    }
  }

  void _applyUserPosition(
    Position position, {
    required UserLocationFreshness freshness,
  }) {
    if (!mounted) return;
    if (!_shouldApplyUserPosition(position, freshness: freshness)) return;
    final service = ref.read(preferredLocationServiceProvider);
    final recovered =
        service.isAccepted(position) &&
        _displayedLocationRecoveryRevision != service.recoveryRevision;
    if (recovered) {
      _displayedLocationRecoveryRevision = service.recoveryRevision;
      _userLocationAnimation?.dispose();
      _userLocationAnimation = null;
      _userLocationAnimationStart = null;
      _userLocationAnimationEnd = null;
    }
    _userLocationStaleTimer?.cancel();
    final point = Point(
      latitude: position.latitude,
      longitude: position.longitude,
    );
    final previous = _userPosition;
    final appearanceChanged =
        previous?.latitude != position.latitude ||
        previous?.longitude != position.longitude ||
        previous?.accuracy != position.accuracy ||
        _validUserHeading(previous) != _validUserHeading(position) ||
        _userLocationFreshness != freshness;
    _userPosition = position;
    _userLocationFreshness = freshness;
    if (freshness == UserLocationFreshness.current &&
        _locationSettingsDisabled != null) {
      setState(() => _locationSettingsDisabled = null);
    }
    final isNavigating = ref.read(navigationProvider) != null;
    if (isNavigating) {
      _displayedUserPoint = point;
    } else {
      final moveMarker = (kIsWeb || recovered) && _displayedUserPoint != point;
      if (moveMarker) _displayedUserPoint = point;
      if (appearanceChanged || moveMarker) setState(() {});
      if (!kIsWeb && !recovered) {
        _animateDisplayedUserPoint(point);
      } else if (moveMarker) {
        unawaited(_syncFollowingCamera(target: point, durationSeconds: 0));
      }
    }
    if (freshness == UserLocationFreshness.current) {
      _lastLiveLocationAt = DateTime.now();
      if (_usesManagedAndroidLocation) {
        if (kDebugMode) {
          debugPrint(
            '[ParkTrackLocation] marker freshness=current '
            'reason=live_android_fix opacity=${userLocationMarkerOpacity(freshness)}',
          );
        }
      }
      _userLocationStaleTimer = Timer(
        _userLocationFreshnessDuration,
        _markUserPositionStale,
      );
    }
  }

  void _animateDisplayedUserPoint(Point target) {
    if (_userLocationAnimationEnd == target) return;
    final start = _displayedUserPoint;
    if (start == null) {
      _displayedUserPoint = target;
      _dynamicMapRevision.value++;
      unawaited(_syncFollowingCamera(target: target, durationSeconds: 0.3));
      return;
    }
    if ((start.latitude - target.latitude).abs() < 0.000001 &&
        (start.longitude - target.longitude).abs() < 0.000001) {
      return;
    }
    _userLocationAnimation?.dispose();
    _userLocationAnimationStart = start;
    _userLocationAnimationEnd = target;
    _userLocationAnimation =
        AnimationController(vsync: this, duration: _userLocationMoveDuration)
          ..addListener(_tickDisplayedUserPoint)
          ..addStatusListener((status) {
            if (status == AnimationStatus.completed ||
                status == AnimationStatus.dismissed) {
              _userLocationAnimation?.dispose();
              _userLocationAnimation = null;
              _userLocationAnimationStart = null;
              _userLocationAnimationEnd = null;
              _scheduleFollowingCamera();
            }
          })
          ..forward();
    unawaited(
      _syncFollowingCamera(
        target: target,
        durationSeconds: _userLocationMoveDuration.inMilliseconds / 1000,
      ),
    );
  }

  void _tickDisplayedUserPoint() {
    final animation = _userLocationAnimation;
    final start = _userLocationAnimationStart;
    final end = _userLocationAnimationEnd;
    if (animation == null || start == null || end == null || !mounted) return;
    final eased = Curves.easeInOutCubic.transform(animation.value);
    final point = interpolateMapPoint(start, end, eased);
    _displayedUserPoint = point;
    _dynamicMapRevision.value++;
  }

  bool _shouldApplyUserPosition(
    Position position, {
    required UserLocationFreshness freshness,
  }) {
    final current = _userPosition;
    if (current == null) return true;
    return position.timestamp.isAfter(current.timestamp) ||
        (freshness == UserLocationFreshness.current &&
            !identical(position, current) &&
            ref.read(preferredLocationServiceProvider).isAccepted(position)) ||
        (freshness == UserLocationFreshness.current &&
            _userLocationFreshness == UserLocationFreshness.stale &&
            position.timestamp == current.timestamp);
  }

  void _markUserPositionStale() {
    if (!mounted ||
        _userPosition == null ||
        _userLocationFreshness == UserLocationFreshness.stale) {
      return;
    }
    final lastLiveLocationAt = _lastLiveLocationAt;
    if (lastLiveLocationAt != null) {
      final liveAge = DateTime.now().difference(lastLiveLocationAt);
      if (!liveAge.isNegative && liveAge < _userLocationFreshnessDuration) {
        _userLocationStaleTimer?.cancel();
        _userLocationStaleTimer = Timer(
          _userLocationFreshnessDuration - liveAge,
          _markUserPositionStale,
        );
        return;
      }
    }
    if (kDebugMode) {
      debugPrint(
        '[ParkTrackLocation] marker freshness=stale '
        'reason=timer_or_provider_error opacity=${userLocationMarkerOpacity(UserLocationFreshness.stale)}',
      );
    }
    setState(() => _userLocationFreshness = UserLocationFreshness.stale);
    _dynamicMapRevision.value++;
  }

  double? _validUserHeading(Position? position) {
    if (position == null) return null;
    final heading = position.heading;
    if (!heading.isFinite || heading < 0) return null;
    return heading;
  }

  double? _routingFixHeading(Position fix) =>
      fix.speed >= 3 && fix.headingAccuracy >= 0 && fix.headingAccuracy <= 45
      ? _validUserHeading(fix)
      : null;

  double? _currentUserHeading() =>
      _deviceHeading ?? _validUserHeading(_userPosition);

  Future<void> _syncFollowingCamera({
    Point? target,
    double durationSeconds = 0.25,
    double? zoom,
  }) async {
    if (_myLocationCameraMode != MyLocationCameraMode.following) return;
    final point =
        target ??
        _displayedUserPoint ??
        (_userPosition == null
            ? null
            : Point(
                latitude: _userPosition!.latitude,
                longitude: _userPosition!.longitude,
              ));
    if (point == null) return;
    final heading = _currentUserHeading();
    final azimuth = heading != null && heading.isFinite
        ? heading
        : _currentAzimuth;
    final targetZoom = (zoom ?? _followingZoomTarget ?? _currentZoom)
        .clamp(_minMapZoom, _maxMapZoom)
        .toDouble();
    _followingZoomTarget = targetZoom;
    if (kIsWeb) {
      final margins = _getCurrentMapMargins();
      _webMapController.follow(
        point.latitude,
        point.longitude,
        targetZoom,
        azimuth,
        top: margins.top,
        right: margins.right,
        bottom: margins.bottom,
        left: margins.left,
        durationSeconds: durationSeconds,
      );
      return;
    }
    await _mapController?.moveCamera(
      CameraUpdate.newCameraPosition(
        CameraPosition(
          target: point,
          zoom: targetZoom,
          azimuth: azimuth,
          tilt: _currentTilt,
        ),
      ),
      animation: MapAnimation(duration: durationSeconds),
    );
  }

  bool _followingCameraScheduled = false;

  void _scheduleFollowingCamera({double durationSeconds = 0}) {
    if (_followingCameraScheduled ||
        _zoomMoveInFlight ||
        _userLocationAnimation != null ||
        _myLocationCameraMode != MyLocationCameraMode.following) {
      return;
    }
    _followingCameraScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _followingCameraScheduled = false;
      if (!mounted) return;
      unawaited(_syncFollowingCamera(durationSeconds: durationSeconds));
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  void _resetMyLocationCameraMode() {
    _followingZoomTarget = null;
    if (_myLocationCameraMode == MyLocationCameraMode.free || !mounted) return;
    setState(() => _myLocationCameraMode = MyLocationCameraMode.free);
  }

  double _navigationHeading(NavigationData nav) => nav.hasMoved
      ? nav.heading
      : _deviceHeading ?? _validUserHeading(_userPosition) ?? 0;

  void _observeNavigationRoll(NavigationData? previous, NavigationData? nav) {
    if (nav == null) _navigationRollEstimator.reset();
    final target = nav == null
        ? 0.0
        : _navigationRollEstimator.observe(
            fixMicros: nav.fixId,
            speedKmh: nav.speedKmh,
            headingDegrees: nav.heading,
            route: nav.preparedRoute,
            match: nav.routeMatch,
            reliable:
                nav.hasMoved &&
                nav.isSnapped &&
                !nav.isOffRoute &&
                !nav.isRecalculating,
          );
    _setNavigationRoll(target);
    if (target == 0) {
      _navigationRollExpiry?.cancel();
      return;
    }
    if (nav?.fixId == previous?.fixId) return;
    _navigationRollExpiry?.cancel();
    _navigationRollExpiry = Timer(NavigationBodyRoll.timeout, () {
      if (!mounted) return;
      _navigationRollEstimator.reset();
      if (kIsWeb) {
        setState(() => _setNavigationRoll(0));
      } else {
        _setNavigationRoll(0);
      }
    });
  }

  void _setNavigationRoll(double target) {
    if (target == _navigationBodyRoll) return;
    _navigationBodyRoll = target;
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;
    unawaited(
      _mapController
          ?.setAndroidNavigationMarkerVisualState(bodyRoll: target)
          .onError<PlatformException>((_, _) {}),
    );
  }

  EdgeInsets _navigationMargins() {
    final media = MediaQuery.of(context);
    final height = media.size.height;
    return EdgeInsets.fromLTRB(
      media.padding.left + 18,
      math.min(media.padding.top + _navigationHeaderHeight + 20, height * .48),
      media.padding.right + 64,
      math.min(
        media.padding.bottom + _navigationPanelHeight + 18,
        height * .35,
      ),
    );
  }

  void _scheduleNavigationCamera({double seconds = 0.44}) {
    if (_navigationFrameScheduled ||
        !_navigationFollowing ||
        (_navigationCameraTransition?.isActive ?? false)) {
      return;
    }
    if (!kIsWeb) {
      _startNavigationCameraTicker();
      return;
    }
    _navigationFrameScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _navigationFrameScheduled = false;
      if (mounted) unawaited(_moveNavigationCamera(seconds: seconds));
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  Future<bool>? _moveNavigationCamera({
    double seconds = 0.44,
    bool recenter = false,
    double? frameSeconds,
  }) {
    final nav = ref.read(navigationProvider);
    if (nav == null ||
        !_navigationFollowing ||
        (!recenter && (_navigationCameraTransition?.isActive ?? false))) {
      return null;
    }
    final heading = _navigationHeadingUp ? _visualNavigationHeading(nav) : 0.0;
    final target = _navigationMarkerPoint ?? nav.currentPosition;
    final margins = _navigationMargins();
    final fixId = nav.fixId;
    final fixAgeMicros = fixId == null
        ? -1
        : DateTime.now().microsecondsSinceEpoch - fixId;
    final routeMatch = nav.routeMatch;
    final zoom = _navigationZoom.update(
      fixTime: fixId == null ? null : Duration(microseconds: fixId),
      speedKmh: nav.speedKmh,
      nextTurn: nav.nextTurn,
      followingTurnSpacing: routeMatch == null
          ? null
          : nav.preparedRoute?.distanceBetweenUpcomingTurns(routeMatch),
      viewportHeight: MediaQuery.sizeOf(context).height - margins.vertical,
      available:
          fixAgeMicros >= 0 &&
          fixAgeMicros <= AdaptiveNavigationZoom.maximumFixAge.inMicroseconds &&
          nav.isSnapped &&
          !nav.isOffRoute &&
          !nav.isRecalculating,
      neutralZoom: _myLocationZoom,
    );
    final tilt = _adaptiveTiltAngle(nav, margins);
    final viewport = MediaQuery.sizeOf(context);
    final frame = frameNavigationManeuver(
      marker: target,
      route: nav.isSnapped && !nav.isRecalculating ? nav.preparedRoute : null,
      match: nav.routeMatch,
      turn: nav.nextTurn,
      viewport: Size(
        viewport.width - margins.horizontal,
        viewport.height - margins.vertical,
      ),
      bearing: heading,
      zoom: zoom,
      tilt: tilt,
    );
    final cruising =
        nav.nextTurn == null ||
        nav.nextTurn!.direction == TurnDirection.arrive ||
        nav.nextTurn!.distanceMeters > 135;
    final frameCenter = cruising
        ? navigationCruiseCameraCenter(
            marker: target,
            bearing: heading,
            zoom: frame.zoom,
            viewport: Size(
              viewport.width - margins.horizontal,
              viewport.height - margins.vertical,
            ),
          )
        : frame.center;
    final desired = NavigationCameraPose(
      center: frameCenter,
      bearing: heading,
      zoom: frame.zoom,
      tilt: tilt,
    );
    _traceNavigationCamera(nav, desired, viewport, margins, recenter: recenter);
    Future<bool>? nativeMove;
    if (kIsWeb) {
      final departureDistance = nav.distanceToRouteStart;
      _webMapController.follow(
        frameCenter.latitude,
        frameCenter.longitude,
        departureDistance == null
            ? frame.zoom
            : navigationDepartureZoom(
                normalZoom: frame.zoom,
                latitude: target.latitude,
                distanceMeters: departureDistance,
                viewportShortSide: MediaQuery.sizeOf(context).shortestSide,
              ),
        heading,
        tilt: tilt,
        top: margins.top,
        right: margins.right,
        bottom: margins.bottom,
        left: margins.left,
        durationSeconds: seconds,
      );
    } else {
      final current =
          _displayedNavigationCamera ??
          NavigationCameraPose(
            center: _lastCameraTarget ?? frameCenter,
            bearing: _currentAzimuth,
            zoom: _currentZoom,
            tilt: _currentTilt,
          );
      final next = frameSeconds == null
          ? desired
          : current.advance(desired, frameSeconds);
      if (frameSeconds != null &&
          current.near(desired) &&
          _navigationMarkerAnimation?.isAnimating != true &&
          _navigationHeadingAnimation?.isAnimating != true) {
        _navigationCameraTicker?.stop();
        _traceNavigationCameraEnd('completed');
        return null;
      }
      _displayedNavigationCamera = recenter ? null : next;
      nativeMove = _mapController?.moveCamera(
        CameraUpdate.newCameraPosition(
          CameraPosition(
            target: next.center,
            zoom: next.zoom,
            azimuth: next.bearing,
            tilt: next.tilt,
          ),
        ),
        animation: seconds > 0 ? MapAnimation(duration: seconds) : null,
      );
    }
    if (recenter) {
      _navigationCameraTicker?.stop();
      _navigationCameraTransition?.cancel();
      _navigationCameraTransition = Timer(
        Duration(milliseconds: (seconds * 1000).round()),
        _scheduleNavigationCamera,
      );
    }
    return nativeMove;
  }

  void _traceNavigationCamera(
    NavigationData nav,
    NavigationCameraPose target,
    Size viewport,
    EdgeInsets margins, {
    required bool recenter,
  }) {
    final trace = NavigationTrace.sink;
    final now = _cameraTraceClock.elapsedMilliseconds;
    if (trace == null || (!recenter && now - _lastCameraTraceMs < 500)) return;
    _lastCameraTraceMs = now;
    final before = _reportedCameraTarget;
    _reportedCameraTarget = target;
    final usable = Rect.fromLTRB(
      margins.left,
      margins.top,
      viewport.width - margins.right,
      viewport.height - margins.bottom,
    );
    final route = nav.preparedRoute;
    final match = nav.routeMatch;
    final turn = nav.nextTurn;
    final media = MediaQuery.of(context);
    trace('camera_presentation', {
      'phase': before == null
          ? 'started'
          : recenter
          ? 'retargeted'
          : 'sampled',
      'reason': recenter
          ? 'follow_recenter'
          : turn == null
          ? 'follow_position'
          : 'maneuver_framing',
      'currentLatitude': _lastCameraTarget?.latitude,
      'currentLongitude': _lastCameraTarget?.longitude,
      'currentBearing': _currentAzimuth,
      'currentZoom': _currentZoom,
      'currentTilt': _currentTilt,
      'targetLatitude': target.center.latitude,
      'targetLongitude': target.center.longitude,
      'targetBearing': target.bearing,
      'targetZoom': target.zoom,
      'targetTilt': target.tilt,
      'viewport': [usable.left, usable.top, usable.right, usable.bottom],
      'safeArea': [
        media.padding.left,
        media.padding.top,
        media.padding.right,
        media.padding.bottom,
      ],
      'navigationAnchor': [usable.center.dx, usable.top + usable.height * .75],
      'maneuverIndex': route == null || match == null
          ? null
          : route.firstUpcomingManeuverIndex(match),
      'maneuverMeters': turn?.distanceMeters,
    }, false);
    trace('screen_layout', {
      'screenSize': [viewport.width, viewport.height],
      'devicePixelRatio': media.devicePixelRatio,
      'safeArea': [
        media.padding.left,
        media.padding.top,
        media.padding.right,
        media.padding.bottom,
      ],
      'usableViewport': [usable.left, usable.top, usable.right, usable.bottom],
      'markerScreen': null,
      'groundAnchorScreen': null,
      'maneuverScreen': null,
      'markerObscured': null,
      'maneuverObscured': null,
      'visiblePanel': nav.isRecalculating ? 'recalculating' : 'navigation',
      'loading': nav.isRecalculating,
      'maneuver': turn?.direction.name,
    }, false);
    final controller = _mapController;
    if (!kIsWeb &&
        controller != null &&
        route != null &&
        match != null &&
        turn != null &&
        turn.distanceMeters <= 135) {
      final junction = route.matchAtProgress(
        route.progressAt(match) + turn.distanceMeters,
        hintSegment: match.segment,
      );
      final scale = MediaQuery.devicePixelRatioOf(context);
      unawaited(
        controller.getScreenPoint(junction.projectedPoint).then<void>((point) {
          if (point == null || !mounted || NavigationTrace.sink != trace) {
            return;
          }
          final x = point.x / scale;
          final y = point.y / scale;
          trace('maneuver_projection', {
            'segment': junction.segment,
            'x': x,
            'y': y,
            'insideUsableViewport': usable.contains(Offset(x, y)),
          }, false);
        }, onError: (Object _, StackTrace _) {}),
      );
    }
    if (!kIsWeb && controller != null) {
      unawaited(
        controller.getScreenPoint(nav.currentPosition).then<void>((point) {
          if (point == null || !mounted || NavigationTrace.sink != trace) {
            return;
          }
          final scale = MediaQuery.devicePixelRatioOf(context);
          final x = point.x / scale;
          final y = point.y / scale;
          trace('screen_layout', {
            'screenSize': [viewport.width, viewport.height],
            'devicePixelRatio': scale,
            'safeArea': [
              media.padding.left,
              media.padding.top,
              media.padding.right,
              media.padding.bottom,
            ],
            'usableViewport': [
              usable.left,
              usable.top,
              usable.right,
              usable.bottom,
            ],
            'markerScreen': [x, y],
            'groundAnchorScreen': [x, y],
            'markerObscured': !usable.contains(Offset(x, y)),
            'visiblePanel': nav.isRecalculating
                ? 'recalculating'
                : 'navigation',
            'loading': nav.isRecalculating,
            'maneuver': turn?.direction.name,
          }, false);
        }, onError: (Object _, StackTrace _) {}),
      );
    }
  }

  void _traceNavigationCameraEnd(String reason) {
    if (_reportedCameraTarget == null) return;
    _reportedCameraTarget = null;
    NavigationTrace.sink?.call('camera_presentation', {'phase': reason}, false);
  }

  void _startNavigationCameraTicker() {
    if (_mapController == null ||
        _navigationVisualSuspended ||
        (_navigationCameraTransition?.isActive ?? false)) {
      return;
    }
    final ticker = _navigationCameraTicker ??= createTicker(
      _tickNavigationCamera,
    );
    if (ticker.isActive) return;
    _lastCameraFrame = Duration.zero;
    ticker.start();
  }

  void _tickNavigationCamera(Duration elapsed) {
    if (!_navigationFollowing ||
        _navigationVisualSuspended ||
        ref.read(navigationProvider) == null) {
      _navigationCameraTicker?.stop();
      return;
    }
    final frame = elapsed - _lastCameraFrame;
    if (frame < const Duration(milliseconds: 31) ||
        _navigationFollowMovePending) {
      return;
    }
    _lastCameraFrame = elapsed;
    final move = _moveNavigationCamera(
      seconds: 0,
      frameSeconds: (frame.inMicroseconds / 1000000).clamp(.015, .07),
    );
    if (move == null) return;
    _navigationFollowMovePending = true;
    unawaited(
      move
          .then<void>(
            (_) {},
            onError: (Object error, StackTrace stack) {
              if (error is! PlatformException) {
                Error.throwWithStackTrace(error, stack);
              }
            },
          )
          .whenComplete(() => _navigationFollowMovePending = false),
    );
  }

  void _pauseNavigationFollow({required bool finished}) {
    if (ref.read(navigationProvider) == null) return;
    _navigationFollowTimer?.cancel();
    _navigationCameraTransition?.cancel();
    _navigationCameraTicker?.stop();
    _displayedNavigationCamera = null;
    _traceNavigationCameraEnd('gesture_cancelled');
    NavigationTrace.sink?.call('interaction', {
      'id': 'manual_camera_gesture',
      'screen': 'map',
      'action': 'follow_paused',
      'value': {'finished': finished},
    }, false);
    if (_navigationFollowing) {
      setState(() => _navigationFollowing = false);
    }
    if (finished && _routeParkingPreview == null) {
      _navigationFollowTimer = Timer(const Duration(seconds: 7), () {
        if (mounted && ref.read(navigationProvider) != null) {
          _resumeNavigationFollow();
        }
      });
    }
  }

  double _adaptiveTiltAngle(NavigationData nav, EdgeInsets margins) {
    final fixId = nav.fixId;
    final age = fixId == null
        ? -1
        : DateTime.now().microsecondsSinceEpoch - fixId;
    return _navigationTilt.update(
      fixTime: fixId == null ? null : Duration(microseconds: fixId),
      speedKmh: nav.speedKmh,
      nextTurn: nav.nextTurn,
      viewportHeight: MediaQuery.sizeOf(context).height - margins.vertical,
      reliable:
          age >= 0 &&
          age <= AdaptiveNavigationTilt.maximumFixAge.inMicroseconds &&
          nav.isSnapped &&
          !nav.isOffRoute &&
          !nav.isRecalculating,
    );
  }

  void _resumeNavigationFollow() {
    if (_routeParkingPreview != null || ref.read(navigationProvider) == null) {
      return;
    }
    _navigationFollowTimer?.cancel();
    if (!_navigationFollowing) setState(() => _navigationFollowing = true);
    NavigationTrace.sink?.call('interaction', {
      'id': 'camera_follow_restored',
      'screen': 'map',
      'action': 'follow_resumed',
    }, false);
    unawaited(_moveNavigationCamera(seconds: 0.9, recenter: true));
  }

  void _updateNativeTurnSignal(({String key, String side})? signal) {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;
    _nativeSignalBlink?.cancel();
    final side = switch (signal?.side) {
      'left' => -1,
      'right' => 1,
      _ => 0,
    };
    void show(bool on) {
      final controller = _mapController;
      if (mounted && controller != null) {
        unawaited(
          controller
              .setAndroidNavigationMarkerVisualState(
                turnSignalSide: side,
                turnSignalLeftIntensity: on && side < 0 ? 1 : 0,
                turnSignalRightIntensity: on && side > 0 ? 1 : 0,
              )
              .onError<PlatformException>((_, _) {}),
        );
      }
    }

    if (side == 0) {
      show(false);
      return;
    }

    final clock = Stopwatch()..start();
    void blink() {
      final phase = maneuverSignalBlinkPhase(clock.elapsed);
      show(phase.amberOn);
      // Native timers truncate to milliseconds. Round up to avoid firing early.
      const microsPerMs = Duration.microsecondsPerMillisecond;
      final delayMs =
          (phase.timeToNextPhase.inMicroseconds + microsPerMs - 1) ~/
          microsPerMs;
      _nativeSignalBlink = Timer(Duration(milliseconds: delayMs), blink);
    }

    blink();
  }

  void _animateNavigationMarker(NavigationData nav, NavigationData? previous) {
    final motion = nav.poseMotionFrom(
      previous,
      _navigationPose ??
          (previous == null && _displayedUserPoint != null
              ? (point: _displayedUserPoint!, match: null)
              : null),
      suspended: _navigationVisualSuspended,
    );
    _navigationMarkerAnimation?.stop();
    _navigationPoseMotion = motion;
    final trace = NavigationTrace.sink;
    final route = motion.route;
    if (trace != null &&
        (previous?.route != nav.route ||
            motion.start.match?.segment != motion.target.match?.segment ||
            motion.duration == Duration.zero &&
                motion.start.point != motion.target.point)) {
      trace('visual_transition', {
        'reason': previous?.route != nav.route
            ? 'route_replacement'
            : _navigationVisualSuspended
            ? 'visual_suspended'
            : motion.start.match == null
            ? 'geographic_handoff'
            : motion.target.match == null
            ? 'unsnapped'
            : 'matched_segment_changed',
        'durationMs': motion.duration.inMilliseconds,
        'originSegment': motion.start.match?.segment,
        'targetSegment': motion.target.match?.segment,
        'confirmedMeters': nav.confirmedProgressMeters,
        'targetMeters': motion.target.match == null
            ? null
            : route?.progressAt(motion.target.match!),
        'endMeters': motion.tail == null
            ? null
            : route?.progressAt(motion.tail!),
      }, false);
    }
    _navigationTailStart = motion.tail;
    _navigationTailLines = motion.route != null && _navigationTailStart != null
        ? motion.route!.remainingLines(_navigationTailStart!)
        : nav.lines;
    if (motion.duration == Duration.zero) {
      _navigationPose = motion.sample(1);
      _queueNavigationPoseUpdate();
      return;
    }
    final animation = _navigationMarkerAnimation ??= AnimationController(
      vsync: this,
    )..addListener(_sampleNavigationMarker);
    animation.duration = motion.duration;
    animation.forward(from: 0);
  }

  void _sampleNavigationMarker() {
    final motion = _navigationPoseMotion;
    if (motion == null) return;
    // At completion Flutter clears lastElapsedDuration before this listener.
    _navigationPose = motion.sample(_navigationMarkerAnimation!.value);
    _queueNavigationPoseUpdate();
  }

  void _queueNavigationPoseUpdate() {
    _dynamicMapRevision.value++;
    final trace = NavigationTrace.sink;
    final point = _navigationMarkerPoint;
    final now = _navigationCameraClock.elapsedMilliseconds;
    if (trace != null && point != null && now - _lastNativeTraceMs >= 250) {
      _lastNativeTraceMs = now;
      final nav = ref.read(navigationProvider);
      final route = nav?.isSnapped == true ? nav?.preparedRoute : null;
      final routeMatch = nav?.routeMatch;
      double? progress;
      double? trim;
      if (route != null && routeMatch != null) {
        if (_navigationPose?.match case final visualMatch?) {
          progress = route.progressAt(visualMatch);
        }
        trim = progress ?? nav?.confirmedProgressMeters;
      }
      trace('visual', {
        'latitude': point.latitude,
        'longitude': point.longitude,
        'heading': nav == null ? null : _visualNavigationHeading(nav),
        'speedMps': nav == null ? null : nav.speedKmh / 3.6,
        'zoom': _currentZoom,
        'tilt': _currentTilt,
        'cameraLatitude': _lastCameraTarget?.latitude,
        'cameraLongitude': _lastCameraTarget?.longitude,
        'cameraBearing': _currentAzimuth,
        'visualMeters': progress,
        'trimMeters': trim,
        'roll': _navigationBodyRoll,
        'signal': nav?.maneuverSignal?.side,
        'brakes': nav?.brakeLightIntensity,
        'headlights': nav?.headlightReach,
        'skippedSamples': _skippedNativeTraceFrames,
        'following': _navigationFollowing,
        'durationMs': _navigationMarkerAnimation?.duration?.inMilliseconds,
      }, false);
      _skippedNativeTraceFrames = 0;
    } else if (trace != null && point != null) {
      _skippedNativeTraceFrames++;
    } else {
      _skippedNativeTraceFrames = 0;
    }
    final nav = ref.read(navigationProvider);
    if (!kIsWeb && nav != null) {
      final match = _navigationPose?.match;
      final route = nav.preparedRoute;
      if (match != null && route != null && nav.speedKmh >= 2.5) {
        final tangent = route.bearingAt(match);
        final reverse =
            nav.hasMoved &&
            navigationBearingDelta(tangent, nav.heading).abs() > 125;
        _animateNavigationHeading((tangent + (reverse ? 180 : 0)) % 360);
      }
      if (_navigationFollowing) _startNavigationCameraTicker();
    }
  }

  double _visualNavigationHeading(NavigationData nav) {
    return ((_navigationHeadingAnimation?.value ?? _navigationHeading(nav)) +
            360) %
        360;
  }

  void _prepareNavigationLines(NavigationData nav, NavigationData? previous) {
    final route = nav.preparedRoute;
    final match = nav.routeMatch;
    _navigationTailStart = null;
    _navigationLeadLines = const [];
    _navigationTailLines = nav.lines;
    if (!nav.isSnapped ||
        route == null ||
        match == null ||
        _navigationMotionPolicy.correction == Duration.zero) {
      return;
    }
    var earliest = match;
    var latest = match;
    final oldMatch = _navigationMotionPath.isNotEmpty
        ? previous?.routeMatch
        : null;
    RouteMatch forecastEnd(RouteMatch from, CursorForecast forecast) =>
        route.matchAtProgress(
          route.progressAt(from) + NavigationMotionPath(forecast.path).length,
          hintSegment: from.segment,
        );
    for (final candidate in [
      if (oldMatch != null) ...[
        oldMatch,
        if (previous?.cursorForecast case final forecast?)
          forecastEnd(oldMatch, forecast),
      ],
      if (_navigationMotionPolicy.allowForecast)
        if (nav.cursorForecast case final forecast?)
          forecastEnd(match, forecast),
    ]) {
      if (candidate.segment + candidate.t < earliest.segment + earliest.t) {
        earliest = candidate;
      }
      if (candidate.segment + candidate.t > latest.segment + latest.t) {
        latest = candidate;
      }
    }
    _navigationTailStart = latest;
    _navigationTailLines = route.remainingLines(latest);
    _navigationLeadLines = route.linesBetween(earliest, latest);
  }

  void _animateNavigationHeading(double target) {
    if (_navigationHeadingTarget == target) return;
    _navigationHeadingTarget = target;
    final animation = _navigationHeadingAnimation ??=
        AnimationController.unbounded(vsync: this, value: target)
          ..addListener(_queueNavigationPoseUpdate);
    final delta = shortestLongitudeDelta(animation.value, target);
    if (delta == 0) return;
    animation.animateTo(
      animation.value + delta,
      duration: const Duration(milliseconds: 150),
      curve: Curves.easeOut,
    );
  }

  bool _updateManeuverZoom(double zoom) {
    if (zoom == _maneuverCameraZoom) return false;
    if (!kIsWeb && (zoom - _maneuverCameraZoom).abs() >= 0.25) {
      _nativeManeuverGeometryGeneration++;
    }
    _maneuverCameraZoom = zoom;
    return true;
  }

  Point _maneuverViewportCenter(Point point) => Point(
    latitude: (point.latitude * 1000).roundToDouble() / 1000,
    longitude: (point.longitude * 1000).roundToDouble() / 1000,
  );

  bool _showManeuvers(NavigationData? navigation, double viewportWidth) {
    if (navigation == null || _initialNativeManeuverCamera != null) {
      return false;
    }
    final latitude = (_lastCameraTarget ?? navigation.currentPosition).latitude;
    final groundSpan =
        viewportWidth *
        NavigationMapStyle.metersPerLogicalPixel(latitude, _maneuverCameraZoom);
    return _maneuversVisible = NavigationMapStyle.showManeuvers(
      groundSpan * _nativeManeuverScaleCorrection,
      wasVisible: _maneuversVisible,
    );
  }

  Future<void> _sampleNativeManeuverSpan() async {
    final controller = _mapController;
    final target = _lastCameraTarget;
    if (controller == null || target == null) {
      return;
    }
    if (_maneuverSpanSamplePending) {
      _maneuverSpanNeedsSample = true;
      return;
    }
    final size = MediaQuery.sizeOf(context);
    final padding = MediaQuery.paddingOf(context);
    final width = size.width - padding.horizontal;
    final height = size.height - padding.vertical;
    final zoom = _maneuverCameraZoom;
    final nominalSpan =
        width * NavigationMapStyle.metersPerLogicalPixel(target.latitude, zoom);
    // At very wide scales the two screen edges can wrap around the globe.
    // Only measure when the projection could affect visibility.
    if (nominalSpan < NavigationMapStyle.maneuverShowSpanMeters / 3 ||
        nominalSpan > NavigationMapStyle.maneuverHideSpanMeters * 3) {
      return;
    }
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final midY = height * dpr / 2;
    _maneuverSpanSamplePending = true;
    try {
      final edges = await Future.wait([
        controller.getPoint(ScreenPoint(x: 0, y: midY)),
        controller.getPoint(ScreenPoint(x: width * dpr - 1, y: midY)),
      ]);
      if (!mounted ||
          controller != _mapController ||
          zoom != _maneuverCameraZoom) {
        return;
      }
      final navigation = ref.read(navigationProvider);
      final [left, right] = edges;
      if (navigation == null || left == null || right == null) return;
      final correction = navDistanceM(left, right) / nominalSpan;
      if (!correction.isFinite || correction <= 0) return;
      _nativeManeuverScaleCorrection = correction;
      final wasVisible = _maneuversVisible;
      if (_showManeuvers(navigation, width) != wasVisible) {
        _dynamicMapRevision.value++;
      }
    } on PlatformException {
      // The map view can detach while its projection request is in flight.
    } finally {
      _maneuverSpanSamplePending = false;
      if (_maneuverSpanNeedsSample && mounted) {
        _maneuverSpanNeedsSample = false;
        if (ref.read(navigationProvider) != null) {
          unawaited(_sampleNativeManeuverSpan());
        }
      }
    }
  }

  List<RouteManeuverArrow> _maneuverArrows(
    NavigationData? navigation,
    Size viewport,
  ) {
    final route = navigation?.preparedRoute;
    final match = navigation?.routeMatch;
    if (route == null || match == null || navigation!.isOffRoute) {
      return const [];
    }
    final near = _maneuverViewportCenter(
      _lastCameraTarget ?? navigation.currentPosition,
    );
    final input = (
      route: route,
      maneuverIndex: route.firstUpcomingManeuverIndex(match),
      zoom: _maneuverZoomStep,
      near: near,
      viewport: viewport,
    );
    if (input != _cachedManeuverInput) {
      final previous = _cachedManeuverInput;
      _cachedManeuverInput = input;
      final zoom = input.zoom / _maneuverZoomStepsPerLevel;
      final metersPerPixel = NavigationMapStyle.metersPerLogicalPixel(
        near.latitude,
        zoom,
      );
      final candidates = route.maneuverCandidates(
        match,
        zoom,
        near: near,
        // Include margin for tilt, arrow extent and the rounded camera center.
        radiusMeters: viewport.longestSide * metersPerPixel * 1.5 + 150,
      );
      if (kIsWeb) {
        if (previous?.route != route ||
            previous?.maneuverIndex != input.maneuverIndex) {
          _cachedManeuvers = const [];
        }
        final pending = candidates.iterator;
        final arrows = <RouteManeuverArrow>[];
        void prepare(Duration _) {
          if (!mounted ||
              _cachedManeuverInput != input ||
              ref.read(navigationProvider)?.preparedRoute != route) {
            return;
          }
          final budget = Stopwatch()..start();
          do {
            if (!pending.moveNext()) {
              if (!listEquals(_cachedManeuvers, arrows)) {
                _cachedManeuvers = arrows;
                _webManeuversRevision.value++;
              }
              return;
            }
            if (pending.current case final arrow?) arrows.add(arrow);
          } while (budget.elapsedMicroseconds < 4000);
          WidgetsBinding.instance.addPostFrameCallback(prepare);
          WidgetsBinding.instance.ensureVisualUpdate();
        }

        WidgetsBinding.instance.addPostFrameCallback(prepare);
      } else {
        _cachedManeuvers = candidates.whereType<RouteManeuverArrow>().toList(
          growable: false,
        );
      }
    }
    return _cachedManeuvers;
  }

  void _onCameraPositionChanged(
    CameraPosition position,
    CameraUpdateReason reason,
    bool cameraUpdateFinished,
  ) {
    final previousZoomBucket = parkingClusterZoomBucket(_currentZoom);
    final nextZoomBucket = parkingClusterZoomBucket(position.zoom);
    final previousAzimuth = _currentAzimuth;
    final previousTarget = _lastCameraTarget;
    _lastCameraTarget = position.target;
    _currentZoom = position.zoom;
    final maneuverZoomChanged = _updateManeuverZoom(position.zoom);
    _currentTilt = position.tilt;
    _currentAzimuth = position.azimuth;
    _compassAzimuth.value = position.azimuth;
    final navigation = ref.read(navigationProvider);
    if (navigation != null) {
      if (cameraUpdateFinished) unawaited(_sampleNativeManeuverSpan());
      if (reason == CameraUpdateReason.gestures) {
        _pauseNavigationFollow(finished: cameraUpdateFinished);
      }
      if (maneuverZoomChanged ||
          previousTarget == null ||
          _maneuverViewportCenter(previousTarget) !=
              _maneuverViewportCenter(position.target) ||
          (_navigationFollowing &&
              _navigationHeadingUp &&
              (position.azimuth - previousAzimuth).abs() > 0.01)) {
        _dynamicMapRevision.value++;
      }
    }
    final nextLocationMode = locationCameraModeAfterMapCameraUpdate(
      mode: _myLocationCameraMode,
      userGesture: reason == CameraUpdateReason.gestures,
    );
    if (nextLocationMode != MyLocationCameraMode.following) {
      _followingZoomTarget = null;
    } else if (cameraUpdateFinished &&
        !_zoomMoveInFlight &&
        _queuedZoomTarget == null) {
      _followingZoomTarget = position.zoom;
    }
    final showCompass =
        !isMapNorthUp(position.azimuth) ||
        (!cameraUpdateFinished && _showCompass);
    final followingAzimuthChanged =
        nextLocationMode == MyLocationCameraMode.following &&
        (position.azimuth - previousAzimuth).abs() > 0.01;
    if (followingAzimuthChanged) _dynamicMapRevision.value++;
    if (previousZoomBucket != nextZoomBucket ||
        showCompass != _showCompass ||
        nextLocationMode != _myLocationCameraMode) {
      setState(() {
        _showCompass = showCompass;
        _myLocationCameraMode = nextLocationMode;
      });
    }
    if (!cameraUpdateFinished) {
      if (previousZoomBucket != nextZoomBucket) {
        _debounce?.cancel();
        _debounce = Timer(const Duration(milliseconds: 80), _fetchZones);
      }
      return;
    }
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 400), _fetchZones);
  }

  void _onZoneTap(Zone zone) {
    _lastZoneTapAt = DateTime.now();
    final routing = ref.read(routingProvider);
    if (ref.read(navigationProvider) != null ||
        routing.maybeWhen(routePreview: (_) => true, orElse: () => false)) {
      _openRouteParkingPreview(zone);
      return;
    }
    final searchState = ref.read(parkingSearchProvider);
    if (searchState.view == ParkingSearchView.routeBuilding) return;
    final searchIsActive = searchState.view != ParkingSearchView.hidden;
    if (searchIsActive) {
      if (_candidateIds.contains(zone.zoneId)) {
        _selectSearchCandidate(zone.zoneId, knownZone: zone);
        return;
      }
      ref
          .read(parkingSearchProvider.notifier)
          .hidePanel(lastViewedZoneId: zone.zoneId);
    }
    _openParkingDetails(zone);
  }

  void _onMapBackgroundTap() {
    if (shouldIgnoreMapBackgroundTap(
      lastZoneTapAt: _lastZoneTapAt,
      now: DateTime.now(),
    )) {
      return;
    }
    if (_routeParkingPreview != null) {
      if (!_activeAlternativesOpen) _closeRouteParkingPreview();
      return;
    }
    final search = ref.read(parkingSearchProvider);
    if (search.view == ParkingSearchView.details) {
      ref.read(parkingSearchProvider.notifier).backToResults();
      return;
    }
    if (_standaloneSelectedZone != null) {
      _closeStandaloneParkingDetails();
    }
  }

  void _closeStandaloneParkingDetails() {
    setState(() => _standaloneSelectedZone = null);
    final search = ref.read(parkingSearchProvider);
    if (search.view == ParkingSearchView.hidden &&
        search.candidates.isNotEmpty) {
      ref.read(parkingSearchProvider.notifier).backToResults();
    }
  }

  Future<void> _openParkingDetails(Zone zone) async {
    setState(() => _standaloneSelectedZone = zone);
    _scheduleParkingFocus(zone);
  }

  void _traceParkingPreview(String action, Zone zone) {
    NavigationTrace.sink?.call('interaction', {
      'id': 'parking_preview',
      'screen': 'map',
      'action': action,
      'value': {'zoneId': zone.zoneId},
    }, false);
  }

  void _openRouteParkingPreview(Zone zone) {
    final previous = _routeParkingPreview;
    if (previous?.zoneId == zone.zoneId) return;
    if (previous != null) _traceParkingPreview('superseded', previous);
    _traceParkingPreview('parking_selected', zone);
    _navigationFollowTimer?.cancel();
    _navigationCameraTransition?.cancel();
    _navigationCameraTicker?.stop();
    _displayedNavigationCamera = null;
    _traceNavigationCameraEnd('parking_preview');
    _routeFitGeneration++;
    setState(() {
      _clearActiveAlternatives();
      _navigationFollowing = false;
      _routeParkingPreview = zone;
    });
    _traceParkingPreview('entered', zone);
    _scheduleParkingFocus(zone);
  }

  void _closeRouteParkingPreview() {
    final zone = _routeParkingPreview;
    if (zone == null) return;
    _traceParkingPreview('returned_to_route', zone);
    _parkingFocusGeneration++;
    setState(() {
      _clearActiveAlternatives();
      _routeParkingPreview = null;
    });
    if (ref.read(navigationProvider) != null) {
      // Let the map apply the navigation panel's focus area before recentering.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _resumeNavigationFollow();
      });
    } else {
      _scheduleRoutePreviewFit(_routePolyline);
    }
  }

  Future<void> _openCandidateById(int zoneId) async {
    await _selectSearchCandidate(zoneId);
  }

  Future<void> _openAdjacentCandidate(int delta) async {
    if (_parkingDetailsLoading) return;
    final zoneId = ref.read(parkingSearchProvider.notifier).showAdjacent(delta);
    if (zoneId != null) await _selectSearchCandidate(zoneId);
  }

  Future<Zone?> _selectSearchCandidate(int zoneId, {Zone? knownZone}) async {
    final generation = ++_parkingDetailsGeneration;
    var zone = knownZone ?? _resultZonesById[zoneId] ?? _zonesById[zoneId];
    if (zone == null) {
      final search = ref.read(parkingSearchProvider.notifier);
      if (!search.showDetails(zoneId)) return null;
      setState(() => _parkingDetailsLoading = true);
      try {
        zone = await ref.read(zonesRepositoryProvider).getZoneDetails(zoneId);
        if (!mounted ||
            generation != _parkingDetailsGeneration ||
            ref.read(parkingSearchProvider).selectedZoneId != zoneId) {
          return null;
        }
      } catch (error, stackTrace) {
        if (mounted &&
            generation == _parkingDetailsGeneration &&
            ref.read(parkingSearchProvider).selectedZoneId == zoneId) {
          search.backToResults();
          showErrorSnackBar(
            context,
            ref.read(l10nProvider).errorLoadingZones,
            error: error,
            stackTrace: stackTrace,
            s: ref.read(l10nProvider),
            onRetry: () => _openCandidateById(zoneId),
          );
        }
        return null;
      } finally {
        if (mounted && generation == _parkingDetailsGeneration) {
          setState(() => _parkingDetailsLoading = false);
        }
      }
    } else if (_parkingDetailsLoading) {
      setState(() => _parkingDetailsLoading = false);
    }
    if (!mounted) return null;
    _resultZonesById[zone.zoneId] = zone;
    await _openCandidateDetails(zone);
    return zone;
  }

  Future<void> _openCandidateDetails(Zone zone) async {
    if (!ref.read(parkingSearchProvider.notifier).showDetails(zone.zoneId)) {
      return;
    }
    _scheduleParkingFocus(zone);
  }

  void _scheduleParkingFocus(Zone zone) {
    final generation = ++_parkingFocusGeneration;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || generation != _parkingFocusGeneration) return;
        unawaited(_focusZone(zone));
      });
    });
  }

  Future<void> _focusZone(Zone zone) async {
    if (zone.geometry.isEmpty) return;
    _resetMyLocationCameraMode();
    final target = centroid(zone.geometry);
    final knownZones = _mergeResultZones(ref.read(filteredZonesProvider));
    final targetZoom = math
        .max(
          _currentZoom,
          parkingZoneIsolationZoom(
            knownZones,
            zone.zoneId,
            currentZoom: _currentZoom,
            minimumZoom: _myLocationZoom,
          ),
        )
        .clamp(_minMapZoom, _maxMapZoom)
        .toDouble();
    if (kIsWeb) {
      final margins = _routeParkingPreview != null
          ? _getCurrentMapMargins()
          : EdgeInsets.fromLTRB(24, 88, 24, _detailsPanelHeight + 20);
      _webMapController.focus(
        target.latitude,
        target.longitude,
        targetZoom,
        top: margins.top,
        right: margins.right,
        bottom: margins.bottom,
        left: margins.left,
      );
      return;
    }
    await _mapController?.moveCamera(
      CameraUpdate.newCameraPosition(
        CameraPosition(
          target: target,
          zoom: targetZoom,
          azimuth: _currentAzimuth,
          tilt: _currentTilt,
        ),
      ),
      animation: const MapAnimation(duration: 0.65),
    );
  }

  Future<void> _onCandidateAction(
    CandidateAction action,
    RouteCandidate candidate,
    Zone? zone,
  ) async {
    switch (action) {
      case CandidateAction.go:
        ref.read(parkingSearchProvider.notifier).startRoute(candidate.zoneId);
        await _buildRouteForZone(
          candidate.zoneId,
          candidate: candidate,
          knownZone: zone,
        );
      case CandidateAction.openExternal:
        if (zone == null || zone.geometry.isEmpty) return;
        final point = centroid(zone.geometry);
        await _openExternalMap(point.latitude, point.longitude);
    }
  }

  Future<void> _buildRouteFromSearchCard(
    Zone zone,
    RouteCandidate? candidate,
  ) async {
    ref.read(parkingSearchProvider.notifier).startRoute(zone.zoneId);
    await _buildRouteForZone(
      zone.zoneId,
      candidate: candidate,
      knownZone: zone,
    );
  }

  Future<void> _openExternalMap(
    double latitude,
    double longitude, {
    bool navigator = false,
  }) async {
    try {
      if (navigator) {
        await openYandexNavigatorRoute(latitude, longitude);
      } else {
        await openYandexMapsRoute(latitude, longitude, reportMissingApp: true);
      }
    } catch (error) {
      if (!mounted) return;
      await showExternalNavigationAlert(
        context,
        error,
        ref.read(l10nProvider).externalMapOpenError,
      );
    }
  }

  Future<void> _shareLink(Uri uri, String title, {String? text}) async {
    try {
      await shareParkTrackLink(context, uri: uri, title: title, text: text);
    } catch (error, stackTrace) {
      if (!mounted) return;
      showErrorSnackBar(
        context,
        ref.read(l10nProvider).unknownError,
        error: error,
        stackTrace: stackTrace,
        s: ref.read(l10nProvider),
      );
    }
  }

  String _parkingShareText(Zone zone, String? address) {
    final title = '${ref.read(l10nProvider).parkingNumber}${zone.zoneId}';
    final cleanAddress = address?.trim();
    if (cleanAddress == null || cleanAddress.isEmpty) return title;
    return '$title\n$cleanAddress';
  }

  Future<void> _onClusterTap(ParkingCluster cluster) async {
    final controller = _mapController;
    if (controller == null) return;
    final camera = await controller.getCameraPosition();
    final targetZoom = parkingClusterExpansionZoom(
      _cachedMapZones ?? const [],
      cluster.zoneIds,
      camera.zoom,
    );
    await controller.moveCamera(
      CameraUpdate.newCameraPosition(
        CameraPosition(
          target: cluster.center,
          zoom: targetZoom,
          azimuth: camera.azimuth,
          tilt: camera.tilt,
        ),
      ),
      animation: const MapAnimation(duration: 0.3),
    );
  }

  ParkingClusteringResult _clusteringFor(List<Zone> zones) {
    final zoom = parkingClusterZoomBucket(_currentZoom);
    if (!identical(_cachedClusteringZones, zones) ||
        _cachedClusteringZoom != zoom ||
        _cachedClustering == null) {
      _cachedClusteringZones = zones;
      _cachedClusteringZoom = zoom;
      _cachedClustering = clusterParkingZones(zones, zoom);
      _cachedMapZones = null;
      _cachedZoneLabels = null;
    }
    return _cachedClustering!;
  }

  Future<void> _updateClusterBitmaps(
    ParkingClusteringResult clustering, {
    required Brightness brightness,
  }) async {
    final requiredClusters = clustering.clusters
        .where((cluster) {
          final key = parkingClusterBitmapKey(cluster, brightness: brightness);
          return !_clusterLabelCache.containsKey(key) &&
              !_clusterBitmapRequests.contains(key);
        })
        .toList(growable: false);
    if (requiredClusters.isEmpty) return;
    final requestedKeys = requiredClusters
        .map(
          (cluster) => parkingClusterBitmapKey(cluster, brightness: brightness),
        )
        .toSet();
    _clusterBitmapRequests.addAll(requestedKeys);
    try {
      final entries = await Future.wait(
        requiredClusters.map((cluster) async {
          final key = parkingClusterBitmapKey(cluster, brightness: brightness);
          final bytes = await buildParkingClusterBitmap(
            cluster,
            brightness: brightness,
          );
          return MapEntry(key, bytes);
        }),
      );
      if (!mounted) return;
      setState(() {
        _clusterLabelCache.addEntries(entries);
        _cachedZoneLabels = null;
        if (_clusterLabelCache.length > 128) {
          final requiredKeys = clustering.clusters
              .map(
                (cluster) =>
                    parkingClusterBitmapKey(cluster, brightness: brightness),
              )
              .toSet();
          _clusterLabelCache.removeWhere(
            (key, _) => !requiredKeys.contains(key),
          );
        }
      });
    } finally {
      _clusterBitmapRequests.removeAll(requestedKeys);
    }
  }

  List<MapObject> _zoneObjectsFor(
    List<Zone> zones,
    Set<int>? tappableZoneIds,
    Set<int> candidateIds,
    int? selectedZoneId,
    Brightness brightness,
  ) {
    if (!identical(_cachedMapZones, zones) ||
        !setEquals(_cachedTappableZoneIds, tappableZoneIds) ||
        !setEquals(_cachedCandidateIds, candidateIds) ||
        _cachedSelectedZoneId != selectedZoneId ||
        _cachedZoneObjectBrightness != brightness) {
      _cachedMapZones = zones;
      _cachedTappableZoneIds = tappableZoneIds == null
          ? null
          : Set.unmodifiable(tappableZoneIds);
      _cachedCandidateIds = Set.unmodifiable(candidateIds);
      _cachedSelectedZoneId = selectedZoneId;
      _cachedZoneObjectBrightness = brightness;
      _cachedZoneObjects = buildZoneMapObjects(
        zones: zones,
        tappableIds: tappableZoneIds,
        resultIds: candidateIds,
        selectedId: selectedZoneId,
        brightness: brightness,
        onTap: _onZoneTap,
      );
      _cachedZoneLabels = null;
    }
    return _cachedZoneObjects;
  }

  List<MapObject> _zoneLabelsFor(
    List<Zone> zones,
    ParkingClusteringResult clustering,
    Set<int> candidateIds,
    int? selectedZoneId,
    Brightness brightness,
  ) {
    if (_zoneLabelCache.isEmpty && clustering.clusters.isEmpty) {
      return const [];
    }
    if (_cachedZoneLabels == null ||
        !identical(_cachedMapZones, zones) ||
        !identical(_cachedLabelBitmaps, _zoneLabelCache) ||
        _cachedZoneLabelBrightness != brightness) {
      _cachedLabelBitmaps = _zoneLabelCache;
      _cachedZoneLabelBrightness = brightness;
      _cachedZoneLabels = buildZoneLabels(
        zones: zones,
        clustering: clustering,
        zoom: _currentZoom,
        bitmapCache: _zoneLabelCache,
        clusterBitmapCache: _clusterLabelCache,
        zonesById: _zonesById,
        resultIds: candidateIds,
        selectedId: selectedZoneId,
        brightness: brightness,
        onZoneTap: _onZoneTap,
        onClusterTap: _onClusterTap,
      );
    }
    return _cachedZoneLabels!;
  }

  Future<void> _fetchZones({bool invalidateViewportCache = false}) async {
    if (invalidateViewportCache) {
      _lastZoneFetchBbox = null;
      _zoneFetchInFlightBbox = null;
    }
    if (kIsWeb) {
      final camera = _webMapController.camera;
      if (!_webMapReady || camera == null) return;
      await _fetchWebZones(camera);
      return;
    }
    if (_mapController == null) return;
    try {
      final visibleRegion = await _mapController!.getVisibleRegion();
      final bottomLeft = visibleRegion.bottomLeft;
      final topRight = visibleRegion.topRight;
      final dLon = (topRight.longitude - bottomLeft.longitude) * 0.5;
      final dLat = (topRight.latitude - bottomLeft.latitude) * 0.5;
      final bbox = _expandedBboxString(
        west: bottomLeft.longitude - dLon,
        south: bottomLeft.latitude - dLat,
        east: topRight.longitude + dLon,
        north: topRight.latitude + dLat,
      );
      await _fetchZonesForBbox(bbox);
    } catch (e, st) {
      ref.read(rawZonesProvider.notifier).setErrorState(e, st);
    }
  }

  Future<void> _fetchZonesForBbox(String bbox) async {
    if (bbox == _lastZoneFetchBbox || bbox == _zoneFetchInFlightBbox) return;
    _zoneFetchInFlightBbox = bbox;
    try {
      await ref.read(rawZonesProvider.notifier).fetchZones(bbox);
      _lastZoneFetchBbox = bbox;
    } finally {
      if (_zoneFetchInFlightBbox == bbox) _zoneFetchInFlightBbox = null;
    }
  }

  String _expandedBboxString({
    required double west,
    required double south,
    required double east,
    required double north,
  }) {
    String fixed(double value) => value.toStringAsFixed(5);
    return '${fixed(west)},${fixed(south)},${fixed(east)},${fixed(north)}';
  }

  Future<void> _fetchWebZones(WebMapCamera camera) async {
    if ((camera.east - camera.west).abs() < 0.000001 ||
        (camera.north - camera.south).abs() < 0.000001) {
      return;
    }
    final dLon = (camera.east - camera.west) * 0.5;
    final dLat = (camera.north - camera.south) * 0.5;
    final bbox = _expandedBboxString(
      west: camera.west - dLon,
      south: camera.south - dLat,
      east: camera.east + dLon,
      north: camera.north + dLat,
    );
    try {
      await _fetchZonesForBbox(bbox);
    } catch (e, st) {
      ref.read(rawZonesProvider.notifier).setErrorState(e, st);
    }
  }

  void _onWebCameraChanged(WebMapCamera camera) {
    final previousZoomBucket = parkingClusterZoomBucket(_currentZoom);
    final nextZoomBucket = parkingClusterZoomBucket(camera.zoom);
    final previousTarget = _lastCameraTarget;
    final target = Point(
      latitude: camera.latitude,
      longitude: camera.longitude,
    );
    _lastCameraTarget = target;
    _currentZoom = camera.zoom;
    final maneuverZoomChanged = _updateManeuverZoom(camera.zoom);
    final navigationActive = ref.read(navigationProvider) != null;
    final maneuverViewportChanged =
        navigationActive &&
        (maneuverZoomChanged ||
            previousTarget == null ||
            _maneuverViewportCenter(previousTarget) !=
                _maneuverViewportCenter(target));
    _currentAzimuth = camera.azimuth;
    _compassAzimuth.value = camera.azimuth;
    if (camera.userGesture && ref.read(navigationProvider) != null) {
      _pauseNavigationFollow(finished: camera.cameraUpdateFinished);
    }
    final nextLocationMode = locationCameraModeAfterMapCameraUpdate(
      mode: _myLocationCameraMode,
      userGesture: camera.userGesture,
    );
    if (nextLocationMode != MyLocationCameraMode.following) {
      _followingZoomTarget = null;
    } else if (camera.cameraUpdateFinished &&
        !_zoomMoveInFlight &&
        _queuedZoomTarget == null) {
      _followingZoomTarget = camera.zoom;
    }
    final showCompass =
        !isMapNorthUp(camera.azimuth) ||
        (!camera.cameraUpdateFinished && _showCompass);
    if (maneuverViewportChanged ||
        previousZoomBucket != nextZoomBucket ||
        showCompass != _showCompass ||
        nextLocationMode != _myLocationCameraMode) {
      setState(() {
        _showCompass = showCompass;
        _myLocationCameraMode = nextLocationMode;
      });
    }
    _debounce?.cancel();
    _debounce = Timer(
      previousZoomBucket != nextZoomBucket
          ? const Duration(milliseconds: 80)
          : const Duration(milliseconds: 400),
      () => _fetchWebZones(camera),
    );
  }

  Future<Position?> _getCurrentPosition({
    required double maximumAccuracy,
    required VoidCallback onRetry,
  }) async {
    try {
      final service = ref.read(preferredLocationServiceProvider);
      final pos = await service.acquirePosition(
        maximumAccuracy: maximumAccuracy,
        current: _userPosition,
      );
      if (!mounted) return null;
      if (service.quarantinedReference) return null;
      _applyUserPosition(
        pos,
        freshness: isUserPositionFresh(pos, DateTime.now())
            ? UserLocationFreshness.current
            : UserLocationFreshness.stale,
      );
      _startLocationTracking();
      final latest = _userPosition;
      return latest != null &&
              service.isAccepted(latest) &&
              latest.timestamp.isAfter(pos.timestamp) &&
              latest.accuracy <= maximumAccuracy &&
              LocationAccuracyPolicy.isRecent(latest, DateTime.now())
          ? latest
          : pos;
    } catch (error) {
      if (!mounted) return null;
      final s = ref.read(l10nProvider);
      if (error is PermissionDeniedException) {
        _markUserPositionStale();
        setState(() => _locationSettingsDisabled = false);
      } else if (error is LocationServiceDisabledException) {
        _markUserPositionStale();
        setState(() => _locationSettingsDisabled = true);
      } else {
        _markUserPositionStale();
        showErrorSnackBar(
          context,
          s.currentLocationUnavailable,
          s: s,
          onRetry: onRetry,
        );
      }
      return null;
    }
  }

  Future<Point?> _routingOrigin({
    double maximumAccuracy = LocationAccuracyPolicy.routePreview,
    required VoidCallback onRetry,
  }) async {
    final position = await _getCurrentPosition(
      maximumAccuracy: maximumAccuracy,
      onRetry: onRetry,
    );
    return position == null
        ? null
        : Point(latitude: position.latitude, longitude: position.longitude);
  }

  EdgeInsets _getCurrentMapMargins() {
    final search = ref.read(parkingSearchProvider);
    final routingState = ref.read(routingProvider);
    final navState = ref.read(navigationProvider);
    final isNavigating = navState != null;
    if (_routeParkingPreview != null && !_activeAlternativesOpen) {
      final height = MediaQuery.sizeOf(context).height;
      return EdgeInsets.fromLTRB(
        24,
        isNavigating ? math.min(_navigationHeaderHeight + 20, height * .3) : 88,
        24,
        math.min(_detailsPanelHeight + 20, height * .64),
      );
    }

    final routePreview = routingState.maybeWhen(
      routePreview: (route) => route,
      orElse: () => null,
    );

    final searchResultsVisible =
        {
          ParkingSearchView.loading,
          ParkingSearchView.results,
          ParkingSearchView.routeBuilding,
          ParkingSearchView.error,
        }.contains(search.view) &&
        !isNavigating &&
        routePreview == null;

    final searchDetailsVisible =
        search.view == ParkingSearchView.details &&
        !isNavigating &&
        routePreview == null;

    final standaloneDetailsVisible =
        _standaloneSelectedZone != null &&
        search.view == ParkingSearchView.hidden &&
        !isNavigating &&
        routePreview == null;

    final routePreviewVisible = routePreview != null && !isNavigating;

    final bottomHeight = isNavigating
        ? 0.0
        : routePreviewVisible
        ? _routePreviewPanelHeight
        : searchResultsVisible
        ? _searchPanelHeight
        : searchDetailsVisible
        ? _detailsPanelHeight
        : standaloneDetailsVisible
        ? _detailsPanelHeight
        : 0.0;

    return EdgeInsets.only(
      top: 88, // Search bar
      bottom: bottomHeight > 0 ? bottomHeight + 20 : 0,
      left: 24,
      right: 24,
    );
  }

  Future<void> _goToMyLocation() async {
    if (ref.read(navigationProvider) != null) {
      if (kIsWeb) _webMapController.requestHeading();
      if (_navigationFollowing) {
        setState(() => _navigationHeadingUp = !_navigationHeadingUp);
        if (!kIsWeb) _dynamicMapRevision.value++;
      }
      _resumeNavigationFollow();
      return;
    }

    final pos = await _getCurrentPosition(
      maximumAccuracy: LocationAccuracyPolicy.mapCenter,
      onRetry: _goToMyLocation,
    );
    if (!mounted || pos == null) return;
    _startLocationTracking();

    final margins = _getCurrentMapMargins();
    final target =
        _displayedUserPoint ??
        Point(latitude: pos.latitude, longitude: pos.longitude);
    final action = nextMyLocationButtonAction(
      mode: _myLocationCameraMode,
      currentZoom: _currentZoom,
      targetZoom: _myLocationZoom,
    );
    final nextMode = switch (action) {
      MyLocationButtonAction.centerWithoutZoom => MyLocationCameraMode.centered,
      MyLocationButtonAction.enableFollowing => MyLocationCameraMode.following,
      MyLocationButtonAction.disableFollowing => MyLocationCameraMode.centered,
      MyLocationButtonAction.disableFollowingAndZoom =>
        MyLocationCameraMode.centered,
    };
    if (nextMode == MyLocationCameraMode.following) {
      _followingZoomTarget = _currentZoom;
    } else {
      _followingZoomTarget = null;
    }
    if (mounted) setState(() => _myLocationCameraMode = nextMode);

    if (action == MyLocationButtonAction.enableFollowing) {
      if (kIsWeb) _webMapController.requestHeading();
      await _syncFollowingCamera(target: target, durationSeconds: 0);
      return;
    }

    if (kIsWeb) {
      _webMapController.focus(
        target.latitude,
        target.longitude,
        action == MyLocationButtonAction.disableFollowingAndZoom
            ? _myLocationZoom
            : _currentZoom,
        top: margins.top,
        right: margins.right,
        bottom: margins.bottom,
        left: margins.left,
      );
      return;
    }

    if (!mounted) return;

    await _mapController?.moveCamera(
      CameraUpdate.newCameraPosition(
        CameraPosition(
          target: target,
          zoom: action == MyLocationButtonAction.disableFollowingAndZoom
              ? _myLocationZoom
              : _currentZoom,
          azimuth: _currentAzimuth,
          tilt: _currentTilt,
        ),
      ),
      animation: const MapAnimation(duration: 0.8),
    );
  }

  Future<void> _resetNorth() async {
    if (ref.read(navigationProvider) != null) {
      setState(() => _navigationHeadingUp = false);
      _resumeNavigationFollow();
      return;
    }
    if (kIsWeb) {
      _webMapController.resetNorth();
      return;
    }
    if (_mapController == null) return;
    final pos = await _mapController!.getCameraPosition();
    await _mapController!.moveCamera(
      CameraUpdate.newCameraPosition(
        CameraPosition(target: pos.target, zoom: pos.zoom, azimuth: 0, tilt: 0),
      ),
      animation: const MapAnimation(duration: 0.4),
    );
  }

  Future<void> _changeZoom(
    double delta, {
    required double durationSeconds,
  }) async {
    final effectiveCurrentZoom = _followingZoomTarget ?? _currentZoom;
    final baseZoom = _queuedZoomTarget ?? effectiveCurrentZoom;
    final targetZoom = nextQueuedMapZoom(
      currentZoom: effectiveCurrentZoom,
      queuedZoom: _queuedZoomTarget,
      delta: delta,
    );
    if ((targetZoom - baseZoom).abs() < 0.001) return;
    _pauseNavigationFollow(finished: false);
    _queuedZoomTarget = targetZoom;
    _queuedZoomDurationSeconds = durationSeconds;
    await _drainQueuedZoom();
  }

  Future<void> _drainQueuedZoom() async {
    if (_zoomMoveInFlight) return;
    _zoomMoveInFlight = true;
    try {
      while (mounted && _queuedZoomTarget != null) {
        final targetZoom = _queuedZoomTarget!;
        final durationSeconds = _queuedZoomDurationSeconds;
        final generation = ++_zoomMoveGeneration;
        await _moveCameraToZoom(targetZoom, durationSeconds);
        if (!mounted) return;
        if (generation == _zoomMoveGeneration &&
            _queuedZoomTarget == targetZoom) {
          _queuedZoomTarget = null;
        }
      }
    } finally {
      _zoomMoveInFlight = false;
      if (mounted && _queuedZoomTarget != null) {
        unawaited(_drainQueuedZoom());
      } else if (mounted) {
        _pauseNavigationFollow(finished: true);
        _scheduleFollowingCamera();
      }
    }
  }

  Future<void> _moveCameraToZoom(
    double targetZoom,
    double durationSeconds,
  ) async {
    if (_myLocationCameraMode == MyLocationCameraMode.following) {
      await _syncFollowingCamera(
        zoom: targetZoom,
        durationSeconds: durationSeconds,
      );
      _currentZoom = targetZoom;
      return;
    }
    if (kIsWeb) {
      _webMapController.setZoom(targetZoom, durationSeconds: durationSeconds);
      _currentZoom = targetZoom;
      await Future<void>.delayed(
        Duration(milliseconds: math.max(1, (durationSeconds * 1000).round())),
      );
      return;
    }
    final controller = _mapController;
    final target = _lastCameraTarget;
    if (controller == null || target == null) return;
    await controller.moveCamera(
      CameraUpdate.newCameraPosition(
        CameraPosition(
          target: target,
          zoom: targetZoom,
          azimuth: _currentAzimuth,
          tilt: _currentTilt,
        ),
      ),
      animation: MapAnimation(duration: durationSeconds),
    );
    _currentZoom = targetZoom;
  }

  Future<void> _zoomIn() async {
    await _changeZoom(_tapZoomStep, durationSeconds: _tapZoomDurationSeconds);
  }

  Future<void> _zoomOut() async {
    await _changeZoom(-_tapZoomStep, durationSeconds: _tapZoomDurationSeconds);
  }

  Future<void> _zoomInContinuously() async {
    await _changeZoom(_holdZoomStep, durationSeconds: _holdZoomDurationSeconds);
  }

  Future<void> _zoomOutContinuously() async {
    await _changeZoom(
      -_holdZoomStep,
      durationSeconds: _holdZoomDurationSeconds,
    );
  }

  Future<void> _openSearch() async {
    final webCamera = kIsWeb ? _webMapController.camera : null;
    final bias = webCamera != null
        ? SearchBias(
            latitude: webCamera.latitude,
            longitude: webCamera.longitude,
            south: webCamera.south,
            west: webCamera.west,
            north: webCamera.north,
            east: webCamera.east,
          )
        : _userPosition != null
        ? SearchBias(
            latitude: _userPosition!.latitude,
            longitude: _userPosition!.longitude,
          )
        : _lastCameraTarget != null
        ? SearchBias(
            latitude: _lastCameraTarget!.latitude,
            longitude: _lastCameraTarget!.longitude,
          )
        : null;
    ref.read(searchBiasProvider.notifier).state = bias;
    await context.push('/search');
  }

  Future<void> _findParking() async {
    if (_parkingLocationLoading) return;
    setState(() => _parkingLocationLoading = true);
    Point? origin;
    try {
      origin = await _routingOrigin(
        maximumAccuracy: LocationAccuracyPolicy.parking,
        onRetry: _findParking,
      );
    } finally {
      if (mounted) setState(() => _parkingLocationLoading = false);
    }
    if (!mounted || origin == null) return;
    setState(() {
      _routePolyline = null;
      _setPreviewTraffic(null, null);
      _routeDurationSeconds = 0;
      _routeDistanceMeters = 0;
      _activeRouteZoneId = null;
    });
    await ref
        .read(routingProvider.notifier)
        .searchParking(
          originLat: origin.latitude,
          originLon: origin.longitude,
          retry: _findParking,
        );
  }

  List<Zone> _mergeResultZones(List<Zone> zones) {
    if (_resultZonesById.isEmpty) return zones;
    final resultOrder = _resultZonesById.keys.toList(growable: false);
    final hasSameSource =
        identical(_cachedMergedZonesSource, zones) ||
        (_cachedMergedZonesSource != null &&
            listEquals(_cachedMergedZonesSource, zones));
    if (hasSameSource &&
        mapEquals(_cachedMergedResultZones, _resultZonesById) &&
        listEquals(_cachedMergedResultOrder, resultOrder)) {
      _cachedMergedZonesSource = zones;
      return _cachedMergedZones;
    }
    final visibleIds = zones.map((zone) => zone.zoneId).toSet();
    _cachedMergedZonesSource = zones;
    _cachedMergedResultZones = Map<int, Zone>.unmodifiable(_resultZonesById);
    _cachedMergedResultOrder = List<int>.unmodifiable(resultOrder);
    _cachedMergedZones = List<Zone>.unmodifiable([
      ...zones,
      ..._resultZonesById.values.where(
        (zone) => !visibleIds.contains(zone.zoneId),
      ),
    ]);
    return _cachedMergedZones;
  }

  List<Zone> _canonicalizeMapZones(List<Zone> zones) {
    final previous = _canonicalMapZones;
    if (previous != null &&
        (identical(previous, zones) || listEquals(previous, zones))) {
      return previous;
    }
    _canonicalMapZones = zones;
    _zonesById = {
      for (final zone in zones)
        if (zone.geometry.length >= 3) zone.zoneId: zone,
    };
    return zones;
  }

  Future<void> _prepareSearchResults(
    ParkingSearchState searchState,
    List<Zone> visibleZones, {
    bool fitCamera = true,
  }) async {
    if (searchState.candidates.isEmpty) return;
    final signature = searchState.candidates
        .map((candidate) => candidate.zoneId)
        .join(',');
    final visibleById = {for (final zone in visibleZones) zone.zoneId: zone};
    for (final candidate in searchState.candidates) {
      final zone = visibleById[candidate.zoneId];
      if (zone != null) _resultZonesById[candidate.zoneId] = zone;
    }

    if (_preparedResultSignature != signature) {
      _preparedResultSignature = signature;
      _resultZonesById.removeWhere(
        (zoneId, _) => !searchState.resultZoneIds.contains(zoneId),
      );
      final missing = searchState.candidates
          .where((candidate) => !_resultZonesById.containsKey(candidate.zoneId))
          .map((candidate) => candidate.zoneId)
          .toList(growable: false);
      final loaded = await Future.wait(
        missing.map((zoneId) async {
          try {
            return await ref
                .read(zonesRepositoryProvider)
                .getZoneDetails(zoneId);
          } catch (_) {
            return null;
          }
        }),
      );
      if (!mounted || _preparedResultSignature != signature) return;
      for (final zone in loaded.whereType<Zone>()) {
        _resultZonesById[zone.zoneId] = zone;
      }
      setState(() {});
      await _updateZoneBitmaps(
        _mergeResultZones(visibleZones),
        brightness: Theme.of(context).brightness,
      );
    }
    if (fitCamera && mounted) {
      await _fitSearchResults(searchState);
    }
  }

  Future<void> _fitSearchResults(ParkingSearchState searchState) async {
    final points = <Point>[];
    for (final candidate in searchState.candidates) {
      final zone = _resultZonesById[candidate.zoneId];
      if (zone != null && zone.geometry.isNotEmpty) {
        points.add(centroid(zone.geometry));
      } else if (candidate.routePolyline?.lastOrNull case final point?) {
        points.add(point);
      }
    }
    if (points.isEmpty) return;
    if (points.length == 1) {
      final point = points.single;
      points
        ..add(
          Point(
            latitude: point.latitude - 0.001,
            longitude: point.longitude - 0.001,
          ),
        )
        ..add(
          Point(
            latitude: point.latitude + 0.001,
            longitude: point.longitude + 0.001,
          ),
        );
    }
    final bounds = calculateRouteBounds(points);
    if (bounds == null) return;
    _resetMyLocationCameraMode();
    if (kIsWeb) {
      _webMapController.fitBounds(
        bounds.south,
        bounds.west,
        bounds.north,
        bounds.east,
        top: 88,
        right: 24,
        bottom: _searchPanelHeight + 20,
        left: 24,
      );
      return;
    }
    final mediaQuery = MediaQuery.of(context);
    await _mapController?.moveCamera(
      CameraUpdate.newGeometry(
        Geometry.fromBoundingBox(bounds.boundingBox),
        focusRect: routeFocusRect(
          viewport: mediaQuery.size,
          safePadding: mediaQuery.padding,
          bottomPanelHeight: _searchPanelHeight,
          devicePixelRatio: mediaQuery.devicePixelRatio,
        ),
      ),
      animation: const MapAnimation(duration: 0.8),
    );
  }

  Future<void> _fitRoutePreview(List<Point>? polyline) async {
    final routePoints = validRoutePoints(polyline);
    if (routePoints.length < 2) return;
    final mediaQuery = MediaQuery.of(context);
    final mapViewport = Size(
      math.max(1, mediaQuery.size.width - mediaQuery.padding.horizontal),
      math.max(1, mediaQuery.size.height - mediaQuery.padding.vertical),
    );
    final routeMargins = EdgeInsets.fromLTRB(
      32,
      112,
      32,
      _routePreviewPanelHeight + 32,
    );
    _resetMyLocationCameraMode();
    if (kIsWeb) {
      final plan = calculateRouteCameraPlanWithMapMargins(
        routePoints,
        viewport: mapViewport,
        margins: routeMargins,
      );
      if (plan == null) return;
      _webMapController.setCamera(
        plan.center.latitude,
        plan.center.longitude,
        plan.zoom,
        plan.azimuth,
        top: routeMargins.top,
        right: routeMargins.right,
        bottom: routeMargins.bottom,
        left: routeMargins.left,
      );
      return;
    }
    final nativeVisibleSize = Size(
      math.max(1, mapViewport.width - routeMargins.horizontal - 16),
      math.max(1, mapViewport.height - routeMargins.vertical - 16),
    );
    final plan = calculateRouteCameraPlan(
      routePoints,
      viewport: nativeVisibleSize,
      margins: EdgeInsets.zero,
    );
    if (plan == null) return;
    await _mapController?.moveCamera(
      CameraUpdate.newCameraPosition(
        CameraPosition(
          target: plan.center,
          zoom: plan.zoom,
          azimuth: plan.azimuth,
          tilt: 0,
        ),
      ),
      animation: const MapAnimation(duration: 0.7),
    );
  }

  void _scheduleRoutePreviewFit(List<Point>? polyline) {
    final generation = ++_routeFitGeneration;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || generation != _routeFitGeneration) return;
        unawaited(_fitRoutePreview(polyline));
      });
    });
  }

  Future<Zone?> _resolveRouteZone(int zoneId) async {
    final cached =
        _resultZonesById[zoneId] ??
        _zonesById[zoneId] ??
        (_standaloneSelectedZone?.zoneId == zoneId
            ? _standaloneSelectedZone
            : null);
    if (cached != null) return cached;
    try {
      return await ref.read(zonesRepositoryProvider).getZoneDetails(zoneId);
    } catch (_) {
      return null;
    }
  }

  Future<RouteGeometry?> _requestRouteGeometry(
    Point origin,
    Point target,
  ) async {
    final options = await _requestOptions(origin, target);
    final route = options.firstOrNull?.route;
    if (!mounted || route == null || route.points.length < 2) return null;
    _requestedOptions = options;
    _previewOptionsAt = DateTime.now();
    _lastRequestedRoute = route;
    return (
      points: route.points,
      distanceMeters: route.distanceMeters.round(),
      durationSeconds: route.durationSeconds.round(),
    );
  }

  Future<List<RouteOption>> _requestOptions(
    Point from,
    Point to, {
    double? heading,
  }) async {
    NavigationTrace.sink?.call('interaction', {
      'id': 'route_requested',
      'screen': 'map',
      'action': 'request_route_options',
    }, false);
    NavigationTrace.sink?.call('route', {
      'operation': 'options',
      'status': 'requested',
      'latitude': from.latitude,
      'longitude': from.longitude,
      'directionConstraint': heading,
    }, false);
    if (validRoutePoints([from, to]).length != 2) {
      throw const FormatException('Invalid routing coordinates');
    }
    _cancelOptionsRequest();
    if (kIsWeb) {
      final cancellation = YandexWebRouteCancellation();
      _optionsCancellation = cancellation;
      try {
        return _traceRouteOptions(
          routeOptions(
            await requestYandexWebRoutes(
              fromLatitude: from.latitude,
              fromLongitude: from.longitude,
              toLatitude: to.latitude,
              toLongitude: to.longitude,
              heading: heading,
              cancellation: cancellation,
            ).timeout(
              const Duration(seconds: 25),
              onTimeout: () {
                cancellation.cancel();
                throw TimeoutException('Alternative routing timed out');
              },
            ),
          ),
        );
      } finally {
        if (identical(_optionsCancellation, cancellation)) {
          _optionsCancellation = null;
        }
      }
    }
    final request = YandexDriving.requestRoutes(
      points: [
        RequestPoint(point: from, requestPointType: RequestPointType.wayPoint),
        RequestPoint(point: to, requestPointType: RequestPointType.wayPoint),
      ],
      drivingOptions: DrivingOptions(routesCount: 3, initialAzimuth: heading),
    );
    _optionsDrivingSession = request.session;
    try {
      final response = await request.result.timeout(
        const Duration(seconds: 10),
      );
      if (!identical(_optionsDrivingSession, request.session)) return const [];
      return _traceRouteOptions(
        routeOptions(YandexRoute.alternativesFromDrivingResult(response)),
      );
    } finally {
      if (identical(_optionsDrivingSession, request.session)) {
        _optionsDrivingSession = null;
        await _closeOptionsSession(request.session);
      }
    }
  }

  List<RouteOption> _traceRouteOptions(List<RouteOption> options) {
    NavigationTrace.sink?.call('route', {
      'operation': 'options',
      'status': options.isEmpty ? 'empty' : 'received',
      'alternatives': [
        for (final option in options)
          [
            option.route.hasTolls,
            option.route.distanceMeters,
            option.route.durationSeconds,
            [
              for (final p in option.route.points) [p.latitude, p.longitude],
            ],
            option.route.maneuverPositions,
            [for (final edge in option.route.traffic) edge.name],
          ],
      ],
    }, false);
    return options;
  }

  Future<void> _closeOptionsSession(DrivingSession session) async {
    try {
      await session.close().timeout(const Duration(seconds: 1));
    } catch (_) {
      // Session teardown can race with platform-view disposal.
    }
  }

  void _cancelOptionsRequest() {
    _optionsCancellation?.cancel();
    _optionsCancellation = null;
    if (_optionsDrivingSession case final session?) {
      _optionsDrivingSession = null;
      unawaited(_closeOptionsSession(session));
    }
  }

  void _applyPreviewOption(RouteOption option) {
    _selectedPreview = option;
    _routePolyline = option.route.points;
    _routeDurationSeconds = option.route.durationSeconds;
    _routeDistanceMeters = option.route.distanceMeters;
    _setPreviewTraffic(option.route.points, option.route);
    _previewLines = option.prepared.fullLines;
  }

  void _selectRouteOption(RouteOption option) {
    if (_activeAlternativesOpen) {
      if (!_activeOptions.contains(option) ||
          identical(option, _selectedActiveOption)) {
        return;
      }
      setState(() => _selectedActiveOption = option);
    } else {
      if (!_previewOptions.contains(option) ||
          identical(option, _selectedPreview)) {
        return;
      }
      setState(() => _applyPreviewOption(option));
    }
  }

  bool _selectRouteAt(Point point) {
    final options = _activeAlternativesOpen ? _activeOptions : _previewOptions;
    if (options.length < 2) return false;
    final selected = _activeAlternativesOpen
        ? _selectedActiveOption
        : _selectedPreview;
    final metersPerPixel = NavigationMapStyle.metersPerLogicalPixel(
      point.latitude,
      _currentZoom,
    );
    final option = hitTestRouteOptions(
      point,
      options,
      selected,
      metersPerPixel * 16,
    );
    if (option == null) return false;
    _selectRouteOption(option);
    return true;
  }

  (RouteOption, int, Point)? _previewArrowInput;
  List<RouteManeuverArrow> _previewArrows = const [];

  List<RouteManeuverArrow> _previewOptionArrows(RouteOption? option) {
    if (option == null ||
        option.route.maneuverPositions.isEmpty ||
        _currentZoom < 15) {
      return const [];
    }
    final near = _maneuverViewportCenter(
      _lastCameraTarget ?? option.route.points.first,
    );
    final input = (option, _maneuverZoomStep, near);
    if (input == _previewArrowInput) return _previewArrows;
    _previewArrowInput = input;
    final zoom = _maneuverZoomStep / _maneuverZoomStepsPerLevel;
    final route = option.prepared;
    return _previewArrows = List.unmodifiable(
      route
          .maneuverCandidates(
            RouteMatch(
              segment: 0,
              t: 0,
              projectedPoint: route.points.first,
              distanceFromRoute: 0,
            ),
            zoom,
            near: near,
            radiusMeters:
                950 *
                    NavigationMapStyle.metersPerLogicalPixel(
                      near.latitude,
                      zoom,
                    ) +
                100,
          )
          .whereType<RouteManeuverArrow>()
          .take(14),
    );
  }

  RouteOption _guidedOption(NavigationData nav) {
    final joined = joinRouteLines(nav.lines);
    return RouteOption(
      YandexRoute(
        points: joined.points.length >= 2 ? joined.points : nav.route,
        traffic: joined.traffic,
        durationSeconds: nav.remainingSeconds.toDouble(),
        distanceMeters: nav.remainingMeters,
      ),
      guided: true,
    );
  }

  Future<void> _openActiveAlternatives() async {
    final nav = ref.read(navigationProvider);
    final notifier = ref.read(navigationProvider.notifier);
    final destination = notifier.destination;
    if (nav == null || destination == null || _activeAlternativesLoading) {
      return;
    }
    final previous = _selectedActiveOption;
    final guided = _guidedOption(nav);
    final fix = ref
        .read(preferredLocationServiceProvider)
        .recentAcceptedPosition;
    final token = fix == null || nav.locationUncertain
        ? null
        : notifier.beginAlternativeRequest();
    final generation = ++_alternativesGeneration;
    setState(() {
      _activeAlternativesOpen = true;
      _activeAlternativesLoading = token != null;
      _activeAlternativesFailure = null;
      _activeOptions = [guided];
      _selectedActiveOption = guided;
    });
    if (token == null || fix == null) return;
    try {
      final origin = Point(latitude: fix.latitude, longitude: fix.longitude);
      final options = await _requestOptions(origin, destination);
      if (!mounted || generation != _alternativesGeneration) return;
      if (options.isEmpty) throw const AppFailure(AppFailureKind.routeNoRoad);
      final latest = ref.read(navigationProvider);
      if (latest == null) return;
      final current = _guidedOption(latest);
      final choices = <RouteOption>[
        ...options.where((option) => !option.equivalentTo(current)),
        current,
      ];
      if (choices.length > 1 && ref.read(settingsProvider).voiceGuidance) {
        ref
            .read(voiceGuidanceProvider)
            .alternatives(
              latest,
              faster: choices.any(
                (option) =>
                    !option.guided &&
                    option.route.durationSeconds > 0 &&
                    option.route.durationSeconds < latest.remainingSeconds,
              ),
            );
      }
      setState(() {
        _activeOptionsAt = DateTime.now();
        _activeOptions = List.unmodifiable(choices);
        _selectedActiveOption = previous == null
            ? choices.first
            : choices
                      .where(
                        (option) => previous.guided
                            ? option.guided
                            : option.equivalentTo(previous),
                      )
                      .firstOrNull ??
                  choices.first;
      });
    } catch (error) {
      final failure = AppFailure.from(
        error,
        fallback: AppFailureKind.routeLoad,
      );
      NavigationTrace.sink?.call('route', {
        'operation': 'active_options',
        'status': 'failed',
        'failure': failure.kind.name,
      }, false);
      if (mounted && generation == _alternativesGeneration) {
        setState(() => _activeAlternativesFailure = failure);
      }
    } finally {
      notifier.finishAlternativeRequest(token);
      if (mounted && generation == _alternativesGeneration) {
        setState(() => _activeAlternativesLoading = false);
      }
    }
  }

  void _clearActiveAlternatives() {
    _alternativesGeneration++;
    _cancelOptionsRequest();
    _activeAlternativesOpen = false;
    _activeAlternativesLoading = false;
    _activeAlternativesFailure = null;
    _activeOptions = const [];
    _selectedActiveOption = null;
    _parkingOptionsTarget = null;
  }

  Zone _latestParkingZone(Zone zone) =>
      ref
          .read(rawZonesProvider)
          .valueOrNull
          ?.where((current) => current.zoneId == zone.zoneId)
          .firstOrNull ??
      zone;

  Future<void> _openParkingReplacementOptions() async {
    final selected = _routeParkingPreview;
    if (selected == null) return;
    setState(() {
      _clearActiveAlternatives();
      _activeAlternativesOpen = true;
      _activeAlternativesLoading = true;
    });
    final generation = _alternativesGeneration;
    bool current() => mounted && generation == _alternativesGeneration;
    _traceParkingPreview('replacement_requested', selected);
    try {
      final zone = await ref
          .read(zonesRepositoryProvider)
          .getZoneDetails(selected.zoneId);
      if (!current()) return;
      if (!zone.isActive ||
          zone.geometry.isEmpty ||
          !_latestParkingZone(zone).isActive) {
        throw const AppFailure(AppFailureKind.notFound);
      }
      final target = centroid(zone.geometry);
      final locations = ref.read(preferredLocationServiceProvider);
      final accepted = locations.recentAcceptedPosition;
      final fix =
          accepted != null &&
              accepted.accuracy <= LocationAccuracyPolicy.navigationStart
          ? accepted
          : await _getCurrentPosition(
              maximumAccuracy: LocationAccuracyPolicy.navigationStart,
              onRetry: () {
                if (current()) unawaited(_openParkingReplacementOptions());
              },
            );
      if (!current()) return;
      if (fix == null ||
          ref.read(navigationProvider)?.locationUncertain == true) {
        throw const AppFailure(AppFailureKind.routeLoad);
      }
      final nav = ref.read(navigationProvider);
      final heading = nav != null
          ? ref.read(navigationProvider.notifier).routingHeading
          : _routingFixHeading(fix);
      final options = await _requestOptions(
        Point(latitude: fix.latitude, longitude: fix.longitude),
        target,
        heading: heading,
      );
      if (!current()) return;
      if (options.isEmpty) throw const AppFailure(AppFailureKind.routeNoRoad);
      setState(() {
        _routeParkingPreview = zone;
        _parkingOptionsTarget = target;
        _activeOptionsAt = DateTime.now();
        _activeOptions = options;
        _selectedActiveOption = options.first;
      });
      _traceParkingPreview('replacement_options_ready', zone);
    } catch (error) {
      if (!current()) return;
      final failure = AppFailure.from(
        error,
        fallback: AppFailureKind.routeLoad,
      );
      NavigationTrace.sink?.call('route', {
        'operation': 'parking_replacement',
        'status': 'failed',
        'zoneId': selected.zoneId,
        'failure': failure.kind.name,
      }, false);
      setState(() => _activeAlternativesFailure = failure);
    } finally {
      if (current()) setState(() => _activeAlternativesLoading = false);
    }
  }

  void _cancelParkingReplacement() {
    final zone = _routeParkingPreview;
    if (zone == null) return;
    _traceParkingPreview('replacement_cancelled', zone);
    setState(_clearActiveAlternatives);
    _scheduleParkingFocus(zone);
  }

  Future<void> _confirmParkingReplacement(RouteOption option) async {
    final zone = _routeParkingPreview;
    final target = _parkingOptionsTarget;
    if (zone == null || target == null || _confirmingParkingReplacement) return;
    final generation = _alternativesGeneration;
    bool current() =>
        mounted &&
        generation == _alternativesGeneration &&
        identical(option, _selectedActiveOption);
    _confirmingParkingReplacement = true;
    try {
      // Check availability again after the user has spent time comparing routes.
      final latest = await ref
          .read(zonesRepositoryProvider)
          .getZoneDetails(zone.zoneId);
      if (!current()) return;
      if (!latest.isActive ||
          latest.geometry.isEmpty ||
          !_latestParkingZone(latest).isActive) {
        throw const AppFailure(AppFailureKind.notFound);
      }
      if (centroid(latest.geometry) != target) {
        await _openParkingReplacementOptions();
        return;
      }
      if (!await _confirmPaidParking(latest) ||
          !current() ||
          !await _confirmTollRoads(option) ||
          !current()) {
        return;
      }
      if (!_latestParkingZone(latest).isActive) {
        throw const AppFailure(AppFailureKind.notFound);
      }
      final fix = ref
          .read(preferredLocationServiceProvider)
          .recentAcceptedPosition;
      if (fix == null ||
          fix.accuracy > LocationAccuracyPolicy.navigationStart ||
          !_canUseOption(
            option,
            fix,
            _activeOptionsAt,
            heading: ref.read(navigationProvider.notifier).routingHeading,
          )) {
        await _openParkingReplacementOptions();
        return;
      }
      final route = option.route;
      final active = ref.read(navigationProvider) != null;
      if (active &&
          !ref
              .read(navigationProvider.notifier)
              .replaceGuidedRoute(
                route,
                fix,
                parkingDestination: (zoneId: zone.zoneId, point: target),
              )) {
        throw const AppFailure(AppFailureKind.routeLoad);
      }
      if (!active) {
        _requestedOptions = [
          option,
          ..._activeOptions.where((item) => item != option),
        ];
        _previewOptionsAt = _activeOptionsAt;
        _lastRequestedRoute = route;
      }
      setState(() {
        _activeRouteZoneId = zone.zoneId;
        _routeParkingPreview = null;
        _clearActiveAlternatives();
      });
      _parkingFocusGeneration++;
      _traceParkingPreview('destination_replaced', zone);
      if (active) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _resumeNavigationFollow();
        });
      } else {
        ref.read(routingProvider.notifier).showDestinationRoutePreview((
          points: route.points,
          distanceMeters: route.distanceMeters.round(),
          durationSeconds: route.durationSeconds.round(),
        ), zoneId: zone.zoneId);
      }
    } catch (error) {
      if (!current()) return;
      final failure = AppFailure.from(
        error,
        fallback: AppFailureKind.routeLoad,
      );
      NavigationTrace.sink?.call('route', {
        'operation': 'parking_replacement',
        'status': 'confirmation_failed',
        'zoneId': zone.zoneId,
        'failure': failure.kind.name,
      }, false);
      setState(() => _activeAlternativesFailure = failure);
    } finally {
      _confirmingParkingReplacement = false;
    }
  }

  bool _canUseOption(
    RouteOption option,
    Position fix,
    DateTime? requestedAt, {
    double? heading,
  }) {
    if (requestedAt == null ||
        DateTime.now().difference(requestedAt) > const Duration(minutes: 3)) {
      return false;
    }
    return option.canJoin(
      Point(latitude: fix.latitude, longitude: fix.longitude),
      accuracy: fix.accuracy,
      course: heading ?? _routingFixHeading(fix),
    );
  }

  Future<void> _confirmActiveOption() async {
    final option = _selectedActiveOption;
    if (option == null) return;
    if (_routeParkingPreview != null) {
      await _confirmParkingReplacement(option);
      return;
    }
    if (option.guided) {
      setState(_clearActiveAlternatives);
      return;
    }
    if (!await _confirmTollRoads(option) ||
        !mounted ||
        !identical(option, _selectedActiveOption) ||
        ref.read(navigationProvider) == null) {
      return;
    }
    final fix = ref
        .read(preferredLocationServiceProvider)
        .recentAcceptedPosition;
    if (fix != null &&
        _canUseOption(option, fix, _activeOptionsAt) &&
        ref
            .read(navigationProvider.notifier)
            .replaceGuidedRoute(option.route, fix)) {
      setState(_clearActiveAlternatives);
    } else {
      unawaited(_openActiveAlternatives());
    }
  }

  Future<bool> _confirmTollRoads(RouteOption option) async {
    if (!option.route.hasTolls) return true;
    final key = Object.hashAll(option.route.points);
    if (_acceptedTollOptions.contains(key)) return true;
    if (_confirmingTolls) return false;
    _confirmingTolls = true;
    try {
      final s = ref.read(l10nProvider);
      final accepted = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          icon: const Text(
            '₽',
            style: TextStyle(color: Colors.deepOrange, fontSize: 24),
          ),
          title: Text(s.routeTollRoads),
          content: Text(s.routeTollConfirmation),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: Text(s.cancel),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(s.continueNavigation),
            ),
          ],
        ),
      );
      if (accepted == true) _acceptedTollOptions.add(key);
      return accepted == true;
    } finally {
      _confirmingTolls = false;
    }
  }

  Future<YandexRoute?> _requestYandexRoute(
    Point origin,
    Point target, {
    bool enrichment = false,
  }) async {
    if (validRoutePoints([origin, target]).length != 2) {
      throw const FormatException('Invalid routing coordinates');
    }
    if (kDebugMode && !enrichment) {
      final source = ref.read(preferredLocationServiceProvider).acceptedSource;
      final fix = _userPosition;
      debugPrint(
        '[ParkTrackRoute] initial start source=$source '
        'accuracyM=${fix?.accuracy.round()} '
        'ageMs=${fix == null ? null : DateTime.now().difference(fix.timestamp).inMilliseconds}',
      );
    }
    if (kIsWeb) {
      final cancellation = YandexWebRouteCancellation();
      return requestYandexWebRoute(
        fromLatitude: origin.latitude,
        fromLongitude: origin.longitude,
        toLatitude: target.latitude,
        toLongitude: target.longitude,
        cancellation: cancellation,
      ).timeout(
        const Duration(seconds: 25),
        onTimeout: () {
          cancellation.cancel();
          throw TimeoutException('Web routing timed out');
        },
      );
    }
    if (!enrichment) await _drivingSession?.close();
    final request = YandexDriving.requestRoutes(
      points: [
        RequestPoint(
          point: origin,
          requestPointType: RequestPointType.wayPoint,
        ),
        RequestPoint(
          point: target,
          requestPointType: RequestPointType.wayPoint,
        ),
      ],
      drivingOptions: const DrivingOptions(routesCount: 1),
    );
    if (!enrichment) _drivingSession = request.session;
    try {
      final response = await request.result.timeout(
        const Duration(seconds: 10),
      );
      return YandexRoute.fromDrivingResult(response);
    } finally {
      if (identical(_drivingSession, request.session)) {
        _drivingSession = null;
      }
      if (!request.session.isClosed) {
        try {
          await request.session.close().timeout(const Duration(seconds: 1));
        } catch (_) {
          // Session cleanup is independent of the route response.
        }
      }
    }
  }

  List<RouteTraffic> _trafficForGeometry(
    YandexRoute source,
    List<Point> points,
  ) {
    if (source.traffic.length != source.points.length - 1 ||
        !source.traffic.any((level) => level != RouteTraffic.unknown)) {
      return const [];
    }
    if (listEquals(source.points, points)) return source.traffic;
    return PreparedRoute(
      source.points,
      traffic: source.traffic,
    ).trafficAlong(points);
  }

  void _setPreviewTraffic(List<Point>? points, YandexRoute? source) {
    _previewTraffic = points == null || source == null
        ? const []
        : _trafficForGeometry(source, points);
    _previewManeuvers = points == null || source == null
        ? const []
        : _maneuversForGeometry(source, points);
    _previewLines =
        points == null ||
            !_previewTraffic.any((level) => level != RouteTraffic.unknown)
        ? const []
        : PreparedRoute(points, traffic: _previewTraffic).fullLines;
    _previewMetadata =
        points != null && source != null && _isSameRouteGeometry(source, points)
        ? source
        : null;
  }

  bool _isSameRouteGeometry(YandexRoute source, List<Point> points) =>
      listEquals(source.points, points) ||
      listEquals(source.originalPoints, points);

  List<double> _maneuversForGeometry(YandexRoute source, List<Point> points) =>
      listEquals(source.points, points)
      ? source.maneuverPositions
      : PreparedRoute(
          source.points,
        ).maneuversAlong(source.maneuverPositions, points);

  Future<void> _refreshPreviewOptions(
    Point target, {
    bool expired = false,
  }) async {
    final routing = ref.read(routingProvider);
    final previous = _selectedPreview;
    final fix = ref
        .read(preferredLocationServiceProvider)
        .recentAcceptedPosition;
    if (fix == null) {
      if (expired) {
        _showRouteFailure(
          const AppFailure(AppFailureKind.routeLoad),
          () => _refreshPreviewOptions(target, expired: true),
        );
      }
      return;
    }
    try {
      final options = await _requestOptions(
        Point(latitude: fix.latitude, longitude: fix.longitude),
        target,
      );
      if (!mounted ||
          !identical(routing, ref.read(routingProvider)) ||
          ref.read(navigationProvider) != null ||
          options.isEmpty) {
        return;
      }
      final selection = _selectedPreview;
      final matching = selection == null
          ? null
          : options.where(selection.equivalentTo).firstOrNull;
      final selected =
          matching ??
          (identical(previous, selection) || expired
              ? options.first
              : selection!);
      setState(() {
        _previewOptionsAt = DateTime.now();
        _previewOptions = options.contains(selected)
            ? options
            : List.unmodifiable([selected, ...options.take(2)]);
        _applyPreviewOption(selected);
      });
      if (expired) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(ref.read(l10nProvider).routeOptionsExpired)),
        );
      }
    } catch (error) {
      if (expired && mounted && identical(routing, ref.read(routingProvider))) {
        _showRouteFailure(
          error,
          () => _refreshPreviewOptions(target, expired: true),
        );
      }
    }
  }

  Future<void> _buildRouteForZone(
    int zoneId, {
    RouteCandidate? candidate,
    Zone? knownZone,
  }) async {
    if (!mounted || _routeBuilding) return;
    setState(() => _routeBuilding = true);
    try {
      final origin = await _routingOrigin(
        onRetry: () => _buildRouteForZone(
          zoneId,
          candidate: candidate,
          knownZone: knownZone,
        ),
      );
      if (!mounted) return;
      if (origin == null) {
        ref.read(parkingSearchProvider.notifier).backToResults();
        return;
      }
      final zone = knownZone ?? await _resolveRouteZone(zoneId);
      if (!mounted) return;
      if (zone == null || zone.geometry.isEmpty) {
        ref.read(parkingSearchProvider.notifier).backToResults();
        showErrorSnackBar(
          context,
          ref.read(l10nProvider).pointLookupError,
          s: ref.read(l10nProvider),
        );
        return;
      }
      final accepted = await _confirmPaidParking(zone);
      if (!mounted) return;
      if (!accepted) {
        ref.read(parkingSearchProvider.notifier).backToResults();
        return;
      }
      try {
        final candidatePolyline = candidate?.routePolyline;
        final RouteGeometry? geometry =
            candidatePolyline != null && candidatePolyline.length >= 2
            ? (
                points: candidatePolyline,
                distanceMeters:
                    parkingPolylineLengthMeters(candidatePolyline) ?? 0,
                durationSeconds: candidate?.durationFromOriginSeconds ?? 0,
              )
            : null;
        if (!mounted) return;
        await ref
            .read(routingProvider.notifier)
            .buildRoute(
              originLat: origin.latitude,
              originLon: origin.longitude,
              selectedZoneId: zoneId,
              routePolyline: geometry?.points,
              routeDistanceMeters: geometry?.distanceMeters,
              routeDurationSeconds: geometry?.durationSeconds,
              routeGeometryFallback: () =>
                  _requestRouteGeometry(origin, centroid(zone.geometry)),
              retry: () => _buildRouteForZone(
                zoneId,
                candidate: candidate,
                knownZone: zone,
              ),
            );
      } catch (error) {
        if (!mounted) return;
        ref.read(parkingSearchProvider.notifier).backToResults();
        _showRouteFailure(
          error,
          () =>
              _buildRouteForZone(zoneId, candidate: candidate, knownZone: zone),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _routeBuilding = false);
      }
    }
  }

  Future<bool> _confirmPaidParking(Zone zone) async {
    if (zone.pay <= 0 || _acceptedParkingPrices[zone.zoneId] == zone.pay) {
      return true;
    }
    final s = ref.read(l10nProvider);
    final accepted = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        icon: const Icon(Icons.local_parking),
        title: Text(s.paidParkingConfirmation),
        content: Text(formatParkingPrice(zone.pay, s)!),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(s.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(s.continueNavigation),
          ),
        ],
      ),
    );
    if (mounted && accepted == true) {
      _acceptedParkingPrices[zone.zoneId] = zone.pay;
    }
    return accepted == true;
  }

  Future<void> _buildRouteForDestination(Destination destination) async {
    if (_routeBuilding) return;
    if (mounted) setState(() => _routeBuilding = true);
    try {
      final origin = await _routingOrigin(
        onRetry: () => _buildRouteForDestination(destination),
      );
      if (origin == null) return;
      final target = Point(
        latitude: destination.latitude,
        longitude: destination.longitude,
      );
      final geometry = await _requestRouteGeometry(origin, target);
      if (!mounted) return;
      if (geometry == null || geometry.points.length < 2) {
        throw StateError('The routing services returned no driving route');
      }
      ref.read(routingProvider.notifier).showDestinationRoutePreview(geometry);
    } catch (error) {
      if (!mounted) return;
      _showRouteFailure(error, () => _buildRouteForDestination(destination));
    } finally {
      if (mounted) setState(() => _routeBuilding = false);
    }
  }

  Future<void> _startInAppNavigation({
    required int zoneId,
    required double toLat,
    required double toLon,
  }) async {
    if (!mounted || _navBuilding) return;
    final option = _selectedPreview;
    if (option == null ||
        !option.route.hasValidGeometry ||
        !mounted ||
        !identical(option, _selectedPreview)) {
      return;
    }
    if (kIsWeb) _webMapController.requestHeading();
    final previewAtStart = ref.read(routingProvider);
    setState(() => _navBuilding = true);
    try {
      final fix = await _getCurrentPosition(
        maximumAccuracy: LocationAccuracyPolicy.navigationStart,
        onRetry: () =>
            _startInAppNavigation(zoneId: zoneId, toLat: toLat, toLon: toLon),
      );
      if (!mounted ||
          fix == null ||
          !identical(ref.read(routingProvider), previewAtStart)) {
        return;
      }
      final origin = Point(latitude: fix.latitude, longitude: fix.longitude);
      final target = Point(latitude: toLat, longitude: toLon);
      final selectedOption = _selectedPreview;
      YandexRoute? refreshedRoute;
      if (selectedOption != null &&
          !_canUseOption(selectedOption, fix, _previewOptionsAt)) {
        NavigationTrace.sink?.call('interaction', {
          'id': 'navigation_start_location_changed',
          'screen': 'route_selection',
          'action': 'reconcile_origin',
          'result': 'request_replacement_route',
        }, false);
        refreshedRoute = await _requestYandexRoute(origin, target);
        if (refreshedRoute == null || !refreshedRoute.hasValidGeometry) {
          throw const FormatException(
            'The selected route no longer joins the current location',
          );
        }
      }
      var route = refreshedRoute?.points ?? _routePolyline;
      var totalSeconds = _routeDurationSeconds;
      var totalMeters = _routeDistanceMeters;
      var traffic = _previewTraffic;
      var maneuverPositions = _previewManeuvers;
      var metadata = _previewMetadata;

      if (refreshedRoute != null) {
        totalSeconds = refreshedRoute.durationSeconds.toDouble();
        totalMeters = refreshedRoute.distanceMeters.toDouble();
        traffic = refreshedRoute.traffic;
        maneuverPositions = refreshedRoute.maneuverPositions;
        metadata = refreshedRoute;
      }

      if (!mounted || !identical(selectedOption, _selectedPreview)) return;
      final confirmationRoute =
          refreshedRoute ?? (selectedOption ?? option).route;
      if (!await _confirmTollRoads(RouteOption(confirmationRoute)) ||
          !mounted ||
          !identical(selectedOption, _selectedPreview)) {
        NavigationTrace.sink?.call('interaction', {
          'id': 'navigation_start_cancelled',
          'screen': 'route_selection',
          'action': 'press_go',
          'result': 'toll_confirmation_cancelled',
        }, false);
        return;
      }

      if (route == null || route.length < 2) {
        final geometry = await _requestRouteGeometry(origin, target);
        if (!mounted || !identical(ref.read(routingProvider), previewAtStart)) {
          return;
        }
        if (geometry == null) {
          throw const FormatException(
            'The routing service returned no driving route',
          );
        }
        route = geometry.points;
        totalSeconds = geometry.durationSeconds.toDouble();
        totalMeters = geometry.distanceMeters.toDouble();
        metadata = _lastRequestedRoute;
      }
      if (metadata != null && _isSameRouteGeometry(metadata, route)) {
        route = metadata.points;
        traffic = _trafficForGeometry(metadata, route);
        maneuverPositions = metadata.maneuverPositions;
      } else {
        metadata = null;
      }

      _routeFitGeneration++;
      _startLocationTracking();
      final notifier = ref.read(navigationProvider.notifier);
      await notifier.startNavigation(
        zoneId: zoneId,
        route: route,
        traffic: traffic,
        firstUTurnIndex: metadata?.firstUTurnIndex,
        firstUTurnRight: metadata?.firstUTurnRight,
        initialPosition: origin,
        initialFixAt: fix.timestamp,
        initialAccuracy: fix.accuracy,
        requestedOrigin: metadata?.requestedOrigin,
        maneuverPositions: maneuverPositions,
        signalTopology: metadata?.signalTopology ?? const [],
        totalSeconds: totalSeconds,
        totalMeters: totalMeters,
        destLat: toLat,
        destLon: toLon,
        routeLaneSigns: metadata?.routeLaneSigns ?? const [],
        outgoingStreetNames: metadata?.outgoingStreetNames ?? const {},
      );
      NavigationTrace.sink?.call('interaction', {
        'id': 'navigation_started',
        'screen': 'route_selection',
        'action': 'press_go',
        'result': 'started',
      }, false);
      if (!mounted) return;
      if (selectedOption == null &&
          !kIsWeb &&
          !traffic.any((level) => level != RouteTraffic.unknown)) {
        final active = ref.read(navigationProvider)?.route;
        if (active != null) {
          unawaited(_loadNavigationTraffic(notifier, active, origin, target));
        }
      }
    } catch (e) {
      if (mounted && ref.read(navigationProvider) == null) {
        _showRouteFailure(
          e,
          () =>
              _startInAppNavigation(zoneId: zoneId, toLat: toLat, toLon: toLon),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _navBuilding = false);
      }
    }
  }

  void _showRouteFailure(Object error, VoidCallback retry) {
    final strings = ref.read(l10nProvider);
    final failure = AppFailure.from(error, fallback: AppFailureKind.routeLoad);
    NavigationTrace.sink?.call('user_message', {
      'id': 'route_error',
      'phase': 'shown',
      'text': failure.localizedMessage(strings),
      'type': 'snackbar',
      'severity': 'error',
      'trigger': 'route_construction_or_startup',
      'errorCategory': failure.kind.name,
      'automatic': true,
      'actions': ['retry'],
    }, false);
    if (kDebugMode) {
      debugPrint(
        '[ParkTrackRoute] initial failure type=${error.runtimeType} '
        'category=${failure.kind.name} status=${failure.statusCode}',
      );
    }
    showErrorSnackBar(
      context,
      failure.localizedMessage(strings),
      s: strings,
      onRetry: retry,
    );
  }

  Future<void> _loadNavigationTraffic(
    NavigationNotifier notifier,
    List<Point> active,
    Point origin,
    Point target, {
    Future<YandexRoute?>? previewResponse,
  }) async {
    try {
      final source =
          await (previewResponse ??
              _requestYandexRoute(origin, target, enrichment: true));
      if (!mounted ||
          source == null ||
          !identical(ref.read(navigationProvider)?.route, active)) {
        return;
      }
      final sameGeometry = _isSameRouteGeometry(source, active);
      final splitGeometry = sameGeometry && !listEquals(source.points, active)
          ? source.points
          : null;
      notifier.setRouteMetadata(
        active,
        _trafficForGeometry(source, splitGeometry ?? active),
        firstUTurnIndex: sameGeometry ? source.firstUTurnIndex : null,
        firstUTurnRight: sameGeometry ? source.firstUTurnRight : null,
        routeLaneSigns: sameGeometry ? source.routeLaneSigns : null,
        equivalentGeometry: splitGeometry,
        maneuverPositions: _maneuversForGeometry(
          source,
          splitGeometry ?? active,
        ),
        outgoingStreetNames: sameGeometry ? source.outgoingStreetNames : null,
        signalTopology: sameGeometry && source.signalTopology.isNotEmpty
            ? source.signalTopology
            : null,
      );
    } catch (_) {
      // The chosen route remains usable when traffic data is unavailable.
    }
  }

  Future<void> _applyTrafficLayer(
    YandexMapController controller,
    bool visible,
  ) async {
    try {
      await controller.toggleTrafficLayer(visible: visible);
    } catch (_) {
      // Traffic can be unavailable in the installed SDK.
    }
  }

  void _toggleMapTheme(bool isDark) {
    final controller = _mapController;
    if (controller != null) {
      unawaited(controller.setNightModeEnabled(!isDark));
    }
    unawaited(
      ref
          .read(settingsProvider.notifier)
          .setThemeMode(isDark ? ThemeMode.light : ThemeMode.dark),
    );
  }

  void _showFilters(BuildContext context) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (_) => PointerInterceptor(
        intercepting: kIsWeb,
        child: const _FiltersSheet(),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(voiceGuidanceProvider);
    const bottomInset = 0.0;
    final s = ref.watch(l10nProvider);
    final trafficVisible = ref.watch(
      settingsProvider.select((settings) => settings.trafficLayerVisible),
    );
    final markerLights = ref.watch(
      settingsProvider.select((settings) => settings.navigationMarkerLights),
    );
    ref.listen(
      settingsProvider.select((settings) => settings.trafficLayerVisible),
      (_, visible) {
        if (_mapController case final controller?) {
          unawaited(_applyTrafficLayer(controller, visible));
        }
      },
    );
    final visibleZones = ref.watch(filteredZonesProvider);
    final zones = _mergeResultZones(visibleZones);
    final isInitialZonesLoading = ref.watch(
      rawZonesProvider.select((zones) => zones.isLoading && !zones.hasValue),
    );
    final routingState = ref.watch(routingProvider);
    final destination = ref.watch(destinationProvider);
    if (kIsWeb) {
      ref.watch(navigationProvider);
    } else {
      ref.watch(
        navigationProvider.select(
          (nav) => nav == null
              ? null
              : (route: nav.route, uncertain: nav.locationUncertain),
        ),
      );
    }
    final navState = ref.read(navigationProvider);
    final isNavigating = navState != null;
    final isRoutingLoading =
        _parkingLocationLoading ||
        routingState.maybeWhen(searching: () => true, orElse: () => false);
    final routePreview = routingState.maybeWhen(
      routePreview: (route) => route,
      orElse: () => null,
    );
    Point? routePreviewTarget;
    if (routePreview != null) {
      routePreviewTarget = resolveRoutePreviewTarget(
        route: routePreview,
        zones: zones,
        destination: destination,
      );
    }
    final mapDestinationPoint =
        navState?.route.lastOrNull ??
        (_arrivedParkingMarker?.zoneId == _standaloneSelectedZone?.zoneId
            ? _arrivedParkingMarker?.point
            : null) ??
        routePreviewTarget ??
        (destination == null
            ? null
            : Point(
                latitude: destination.latitude,
                longitude: destination.longitude,
              ));

    ref.listen(timeSelectorProvider, (_, _) {
      ref.read(rawZonesProvider.notifier).markAvailabilityPending();
      _resultZonesById.updateAll(
        (_, zone) => zone.copyWith(
          hasForecast: false,
          occupancyUpdatedAt: null,
          forecastFor: null,
          forecastGeneratedAt: null,
        ),
      );
      _timeDebounce?.cancel();
      _timeDebounce = Timer(
        const Duration(milliseconds: 600),
        () => _fetchZones(invalidateViewportCache: true),
      );
    });
    ref.listen(filtersProvider.select((filters) => filters.hideInactive), (
      previous,
      next,
    ) {
      if (previous == null || previous == next) return;
      unawaited(_fetchZones(invalidateViewportCache: true));
    });
    ref.listen(
      filteredZonesProvider,
      (_, next) => _updateZoneBitmaps(
        _mergeResultZones(next),
        brightness: Theme.of(context).brightness,
      ),
    );

    ref.listen(parkingSearchProvider, (previous, next) {
      if (next.view == ParkingSearchView.results &&
          next.candidates.isNotEmpty) {
        final shouldFit =
            previous?.view != ParkingSearchView.results ||
            previous?.candidates != next.candidates;
        unawaited(
          _prepareSearchResults(next, visibleZones, fitCamera: shouldFit),
        );
      }
      if (next.view == ParkingSearchView.hidden &&
          previous?.view != ParkingSearchView.hidden &&
          next.candidates.isEmpty) {
        _preparedResultSignature = null;
        _resultZonesById.clear();
      }
    });

    ref.listen(navigationProvider, (prev, nav) {
      if (prev?.maneuverSignal != nav?.maneuverSignal) {
        _updateNativeTurnSignal(nav?.maneuverSignal);
      }
      final brake = nav?.brakeLightIntensity ?? 0;
      final reach = nav?.headlightReach ?? 1;
      final brakeChanged = brake != (prev?.brakeLightIntensity ?? 0);
      final reachChanged = reach != (prev?.headlightReach ?? 1);
      if (brakeChanged || reachChanged) {
        unawaited(
          _mapController?.setAndroidNavigationMarkerVisualState(
            brakeIntensity: brakeChanged ? brake : null,
            headlightReach: reachChanged ? reach : null,
          ),
        );
      }
      _observeNavigationRoll(prev, nav);
      if (nav == null) {
        _navigationZoom.reset();
        if (prev == null) return;
        if (_routeParkingPreview case final zone?) {
          _traceParkingPreview('navigation_ended', zone);
          _routeParkingPreview = null;
          _parkingFocusGeneration++;
        }
        if (ref.read(navigationProvider.notifier).completedByArrival) {
          final zone = prev.zoneId == destinationRouteZoneId
              ? null
              : _resultZonesById[prev.zoneId] ??
                    visibleZones
                        .where((zone) => zone.zoneId == prev.zoneId)
                        .firstOrNull;
          final point = prev.route.lastOrNull;
          if (zone != null && point != null) {
            _arrivedParkingMarker = (zoneId: zone.zoneId, point: point);
          } else if (prev.zoneId != destinationRouteZoneId && point != null) {
            ref.read(destinationProvider.notifier).state = Destination(
              latitude: point.latitude,
              longitude: point.longitude,
              name: '${s.parkingNumber}${prev.zoneId}',
            );
          }
          _routeFitGeneration++;
          ref.read(routingProvider.notifier).reset();
          if (zone != null) unawaited(_openParkingDetails(zone));
        }
        _navigationFollowTimer?.cancel();
        _navigationCameraTransition?.cancel();
        _navigationCameraTicker?.stop();
        _displayedNavigationCamera = null;
        final lastNavigationPoint = _navigationMarkerPoint;
        _navigationMarkerAnimation?.dispose();
        _navigationMarkerAnimation = null;
        _navigationPoseMotion = null;
        _navigationMotionPolicy = NavigationMotionPolicy.snap;
        _navigationHeadingAnimation?.dispose();
        _navigationHeadingAnimation = null;
        _navigationHeadingTarget = null;
        _navigationTilt.reset();
        _navigationPose = null;
        _navigationMotionPath = const [];
        _cachedManeuverInput = null;
        _cachedManeuvers = const [];
        _maneuversVisible = false;
        _initialNativeManeuverCamera = null;
        setState(() {
          _clearActiveAlternatives();
          _previewOptions = const [];
          _selectedPreview = null;
          _routePolyline = null;
          _lastRequestedRoute = null;
          _setPreviewTraffic(null, null);
          _routeDurationSeconds = 0;
          _routeDistanceMeters = 0;
          _activeRouteZoneId = null;
        });
        final position = _userPosition;
        if (!kIsWeb && lastNavigationPoint != null && position != null) {
          _displayedUserPoint = lastNavigationPoint;
          _animateDisplayedUserPoint(
            Point(latitude: position.latitude, longitude: position.longitude),
          );
        }
        return;
      }
      if (prev == null && _previewOptions.isNotEmpty) {
        _previewOptions = const [];
        _selectedPreview = null;
        _cancelOptionsRequest();
      }
      if (_activeAlternativesOpen &&
          prev != null &&
          !identical(prev.route, nav.route)) {
        final current = _guidedOption(nav);
        _activeOptions = List.unmodifiable([
          for (final option in _activeOptions) option.guided ? current : option,
        ]);
        if (_selectedActiveOption?.guided == true) {
          _selectedActiveOption = current;
        }
      }
      if (!kIsWeb &&
          !_navigationVisualSuspended &&
          (!nav.isSnapped && nav.speedKmh >= 2.5 ||
              _navigationHeadingAnimation == null)) {
        _animateNavigationHeading(_navigationHeading(nav));
      }
      if (prev?.fixId != nav.fixId ||
          prev?.isRecalculating != nav.isRecalculating ||
          prev?.currentPosition != nav.currentPosition ||
          !identical(prev?.route, nav.route)) {
        _navigationMotionPath = nav.advancedAlongRouteFrom(prev);
        final fixTime = nav.fixId ?? prev?.fixId;
        _navigationMotionPolicy = NavigationMotionPolicy.forFix(
          fixTime: fixTime,
          previousFixTime: prev?.fixId != fixTime ? prev?.fixId : null,
          distanceMeters: prev == null
              ? 0
              : navDistanceM(prev.currentPosition, nav.currentPosition),
          speedKmh: nav.speedKmh,
          stationary: nav.movement.stationary,
          sameRoute: !_navigationVisualSuspended && !nav.locationUncertain,
          matchedPath: _navigationMotionPath.length >= 2,
        );
        if (kIsWeb) {
          _prepareNavigationLines(nav, prev);
        } else {
          _animateNavigationMarker(nav, prev);
          _dynamicMapRevision.value++;
        }
      }
      if (prev == null) {
        _navigationFollowing = true;
        _navigationHeadingUp = true;
        _resetMyLocationCameraMode();
        _userLocationAnimation?.dispose();
        _userLocationAnimation = null;
        _userLocationAnimationStart = null;
        _userLocationAnimationEnd = null;
        if (_userPosition case final position?) {
          _displayedUserPoint = Point(
            latitude: position.latitude,
            longitude: position.longitude,
          );
        }
        // The native renderer can display the preview-scale polygons briefly
        // after the initial follow camera has zoomed in.
        final initialCamera = !kIsWeb ? Object() : null;
        _initialNativeManeuverCamera = initialCamera;
        WidgetsBinding.instance.addPostFrameCallback((_) async {
          if (!mounted || _initialNativeManeuverCamera != initialCamera) return;
          try {
            await _moveNavigationCamera(seconds: 0.8, recenter: true);
          } finally {
            if (mounted &&
                initialCamera != null &&
                _initialNativeManeuverCamera == initialCamera) {
              _initialNativeManeuverCamera = null;
              _dynamicMapRevision.value++;
            }
          }
        });
      } else if ((kIsWeb || _navigationMarkerAnimation?.isAnimating != true) &&
          (prev.currentPosition != nav.currentPosition ||
              prev.fixId != nav.fixId ||
              prev.isSnapped != nav.isSnapped ||
              prev.isOffRoute != nav.isOffRoute ||
              prev.isRecalculating != nav.isRecalculating ||
              prev.heading != nav.heading ||
              prev.hasMoved != nav.hasMoved)) {
        _scheduleNavigationCamera();
      }
    });

    ref.listen(rawZonesProvider, (_, next) {
      if (next.hasValue) {
        _lastShownZonesErrorSignature = null;
        return;
      }
      next.whenOrNull(
        error: (e, st) {
          final signature = e.toString();
          if (_lastShownZonesErrorSignature == signature) return;
          _lastShownZonesErrorSignature = signature;
          showErrorSnackBar(
            context,
            ref.read(l10nProvider).errorLoadingZones,
            error: e,
            stackTrace: st,
            s: ref.read(l10nProvider),
            onRetry: () => ref.read(rawZonesProvider.notifier).refresh(),
          );
        },
      );
    });

    ref.listen(routingFailureProvider, (_, event) {
      if (event == null) return;
      _showRouteFailure(event.failure, event.retry);
    });

    ref.listen(destinationProvider, (_, dest) {
      if (dest == null) return;
      if (shouldDismissParkingDetailsForDestination(
        destination: dest,
        hasStandaloneParkingDetails: _standaloneSelectedZone != null,
      )) {
        setState(() => _standaloneSelectedZone = null);
      }
      unawaited(_focusDestination(dest));
    });

    ref.listen(routingProvider, (_, next) async {
      await next.when(
        idle: () async {
          ref.read(navigationProvider.notifier).stop();
          if (!mounted || ref.read(routingProvider) != next) return;
          setState(() {
            if (_routeParkingPreview case final zone?) {
              _traceParkingPreview('route_preview_ended', zone);
              _routeParkingPreview = null;
              _parkingFocusGeneration++;
              _clearActiveAlternatives();
            }
            _cancelOptionsRequest();
            _previewOptions = const [];
            _selectedPreview = null;
            _routePolyline = null;
            _setPreviewTraffic(null, null);
            _routeDurationSeconds = 0;
            _routeDistanceMeters = 0;
            _activeRouteZoneId = null;
          });
        },
        searching: () async {},
        error: (_) async {},
        candidates: (_) async {},
        routePreview: (route) async {
          final matches = zones.where((z) => z.zoneId == route.selectedZoneId);
          double? zoneLat, zoneLon;
          if (matches.isNotEmpty) {
            final zone = matches.first;
            if (zone.geometry.length >= 3) {
              final c = centroid(zone.geometry);
              zoneLat = c.latitude;
              zoneLon = c.longitude;
            }
          }

          final selectedCandidates = route.candidates.where(
            (candidate) => candidate.zoneId == route.selectedZoneId,
          );
          final candidate =
              selectedCandidates.firstOrNull ?? route.candidates.firstOrNull;

          if (zoneLat == null &&
              candidate?.routePolyline != null &&
              candidate!.routePolyline!.isNotEmpty) {
            final lastPoint = candidate.routePolyline!.last;
            zoneLat = lastPoint.latitude;
            zoneLon = lastPoint.longitude;
          }

          final polyline = route.routePolyline ?? candidate?.routePolyline;
          final source = _lastRequestedRoute;
          final exactSource = listEquals(source?.points, polyline)
              ? source
              : null;
          setState(() {
            _routePolyline = polyline;
            _setPreviewTraffic(polyline, exactSource);
            _routeDurationSeconds =
                route.routeDurationSeconds?.toDouble() ??
                candidate?.durationFromOriginSeconds?.toDouble() ??
                0;
            _routeDistanceMeters = route.routeDistanceMeters?.toDouble() ?? 0;
            _activeRouteZoneId = route.selectedZoneId;
            _standaloneSelectedZone = null;
            _previewOptions =
                exactSource != null && _requestedOptions.isNotEmpty
                ? _requestedOptions
                : [
                    if (polyline != null && polyline.length >= 2)
                      RouteOption(
                        YandexRoute(
                          points: polyline,
                          distanceMeters: _routeDistanceMeters,
                          durationSeconds: _routeDurationSeconds,
                        ),
                      ),
                  ];
            _selectedPreview = _previewOptions.firstOrNull;
            if (exactSource == null) _previewOptionsAt = DateTime.now();
            if (_selectedPreview case final option?) {
              _applyPreviewOption(option);
            }
          });
          if (exactSource == null && _routeParkingPreview == null) {
            final target = resolveRoutePreviewTarget(
              route: route,
              zones: zones,
              destination: ref.read(destinationProvider),
            );
            if (target != null) unawaited(_refreshPreviewOptions(target));
          }

          if (_routeParkingPreview != null) return;
          if (calculateRouteBounds(polyline) != null) {
            _scheduleRoutePreviewFit(polyline);
          } else if (zoneLat != null && zoneLon != null) {
            final target = Point(latitude: zoneLat, longitude: zoneLon);
            if (kIsWeb) {
              _webMapController.move(zoneLat, zoneLon, 17);
            } else {
              await _mapController?.moveCamera(
                CameraUpdate.newCameraPosition(
                  CameraPosition(target: target, zoom: 17),
                ),
                animation: const MapAnimation(duration: 0.8),
              );
            }
          }
        },
      );
    });

    final parkingSearchState = ref.watch(parkingSearchProvider);
    final candidateIds = parkingSearchState.resultZoneIds;
    _candidateIds = candidateIds;
    final selectedSearchZoneId =
        parkingSearchState.view == ParkingSearchView.details
        ? parkingSearchState.selectedZoneId
        : null;
    final selectedMapZoneId =
        _routeParkingPreview?.zoneId ??
        selectedSearchZoneId ??
        _standaloneSelectedZone?.zoneId;
    final selectedMarkerZoneId =
        selectedMapZoneId ??
        (isNavigating ? navState.zoneId : _activeRouteZoneId);

    final mapZones = _canonicalizeMapZones(zones);
    final markerBrightness = Theme.of(context).brightness;
    final isDark = markerBrightness == Brightness.dark;
    final viewport = MediaQuery.sizeOf(context);
    final alternatives = _activeAlternativesOpen
        ? _activeOptions
        : isNavigating
        ? const <RouteOption>[]
        : _previewOptions;
    final selectedOption = _activeAlternativesOpen
        ? _selectedActiveOption
        : _selectedPreview;
    final choosingParkingRoute =
        _routeParkingPreview != null && _activeAlternativesOpen;
    final previewingCandidate =
        isNavigating &&
        _activeAlternativesOpen &&
        !choosingParkingRoute &&
        selectedOption?.guided == false;
    final parkingReplacementLines = choosingParkingRoute
        ? selectedOption?.prepared.fullLines
        : null;
    final previewArrows = (!isNavigating || previewingCandidate)
        ? _previewOptionArrows(selectedOption)
        : const <RouteManeuverArrow>[];
    final alternativeColor = isDark
        ? const Color(0xff9fa9ae)
        : const Color(0xff818b90);

    List<PolylineMapObject> routeLine(
      String id,
      List<NavigationRouteLine> lines,
    ) {
      final joined = joinRouteLines(lines);
      if (joined.points.length < 2) return const [];
      final geometry = Polyline(points: joined.points);
      return [
        for (final outline in [true, false])
          PolylineMapObject(
            mapId: MapObjectId(outline ? '${id}_outline' : id),
            polyline: geometry,
            strokeColors: [
              for (final traffic in joined.traffic)
                Color(
                  outline
                      ? traffic.outlineFor(dark: isDark)
                      : traffic.colorFor(dark: isDark),
                ),
            ],
            strokeWidth:
                NavigationMapStyle.routeWidth -
                (outline ? 0 : 2 * NavigationMapStyle.routeOutlineWidth),
            gradientLength: NavigationMapStyle.gradientLength,
            turnRadius: NavigationMapStyle.turnRadius,
            zIndex: outline ? 30 : 31,
          ),
      ];
    }

    if (!kIsWeb &&
        _requestedMarkerBrightness != markerBrightness &&
        zones.isNotEmpty) {
      _requestedMarkerBrightness = markerBrightness;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && Theme.of(context).brightness == markerBrightness) {
          unawaited(
            _updateZoneBitmaps(
              _mergeResultZones(ref.read(filteredZonesProvider)),
              brightness: markerBrightness,
            ),
          );
        }
      });
    }

    List<MapObject> staticMapObjects() {
      final clustering = _clusteringFor(mapZones);
      final zoneObjects = _zoneObjectsFor(
        mapZones,
        isNavigating || routePreview != null ? null : clustering.singletonIds,
        candidateIds,
        selectedMarkerZoneId,
        markerBrightness,
      );
      final zoneLabels = _zoneLabelsFor(
        mapZones,
        clustering,
        candidateIds,
        selectedMarkerZoneId,
        markerBrightness,
      );
      final missingClusterBitmap = clustering.clusters.any((cluster) {
        final key = parkingClusterBitmapKey(
          cluster,
          brightness: markerBrightness,
        );
        return !_clusterLabelCache.containsKey(key) &&
            !_clusterBitmapRequests.contains(key);
      });
      if (missingClusterBitmap) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && Theme.of(context).brightness == markerBrightness) {
            unawaited(
              _updateClusterBitmaps(clustering, brightness: markerBrightness),
            );
          }
        });
      }

      final input = (
        zones: zoneObjects,
        labels: zoneLabels,
        preview: isNavigating || choosingParkingRoute ? null : _routePolyline,
        previewLines: choosingParkingRoute
            ? parkingReplacementLines ?? (isNavigating ? null : _previewLines)
            : isNavigating
            ? (previewingCandidate ? selectedOption!.prepared.fullLines : null)
            : _previewLines,
        route: kIsWeb && isNavigating && !previewingCandidate
            ? _navigationTailLines
            : null,
        alternatives: alternatives,
        selected: selectedOption,
        highlight:
            (navState?.zoneId ?? _activeRouteZoneId) == selectedMarkerZoneId
            ? null
            : navState?.zoneId ?? _activeRouteZoneId,
        dark: isDark,
      );
      if (input == _cachedStaticMapInput) return _cachedStaticMapObjects;
      _cachedStaticMapInput = input;
      return _cachedStaticMapObjects = <MapObject>[
        ...zoneObjects,
        for (final option in input.alternatives)
          if (!identical(option, input.selected))
            PolylineMapObject(
              mapId: MapObjectId('alternative_${identityHashCode(option)}'),
              polyline: Polyline(points: option.prepared.points),
              strokeColor: alternativeColor,
              strokeWidth: NavigationMapStyle.routeWidth * .8,
              zIndex: 24,
              onTap: (_, point) => _selectRouteAt(point),
            ),
        if (input.preview case final points?
            when points.length >= 2 && input.previewLines?.isNotEmpty != true)
          ...routeLine('route_polyline', [
            NavigationRouteLine(0, points, RouteTraffic.unknown),
          ]),
        if (input.previewLines case final lines? when lines.isNotEmpty)
          ...routeLine('route_polyline', lines),
        if (input.route case final lines? when lines.isNotEmpty)
          ...routeLine('navigation_route', lines),
        if (input.highlight case final zoneId?)
          ...buildHighlightZone(mapZones, zoneId, brightness: markerBrightness),
        ...zoneLabels,
      ];
    }

    List<NavigationRouteLine>? cachedTail;
    var tailObjects = <PolylineMapObject>[];
    List<MapObject> dynamicMapObjects() {
      final navState = ref.read(navigationProvider);
      if (!identical(cachedTail, _navigationTailLines)) {
        cachedTail = _navigationTailLines;
        tailObjects = routeLine('navigation_route', _navigationTailLines);
      }
      final showManeuvers = _showManeuvers(
        navState,
        viewport.width - MediaQuery.paddingOf(context).horizontal,
      );
      final managedPosition = !isNavigating ? _userPosition : null;
      final managedPoint = managedPosition == null
          ? null
          : _displayedUserPoint ??
                Point(
                  latitude: managedPosition.latitude,
                  longitude: managedPosition.longitude,
                );
      final managedAccuracy = managedPosition?.accuracy;
      final managedHeading =
          _myLocationCameraMode == MyLocationCameraMode.following
          ? _currentAzimuth
          : _deviceHeading ?? _validUserHeading(managedPosition) ?? 0;
      return <MapObject>[
        if (navState != null && !previewingCandidate) ...tailObjects,
        if (_navigationTailStart case final end?
            when navState?.isSnapped == true && !previewingCandidate)
          if (navState?.preparedRoute case final route?)
            if ((_navigationPose?.match ?? navState?.routeMatch)
                case final marker?)
              ...routeLine(
                'navigation_route_head',
                route.linesBetween(marker, end),
              ),
        for (final maneuver
            in showManeuvers && !previewingCandidate
                ? _maneuverArrows(navState, viewport)
                : previewArrows)
          PolygonMapObject(
            // Replace polygons after a zoom jump because updating in place
            // can briefly reuse the old, differently scaled tessellation.
            mapId: MapObjectId(
              'navigation_maneuver_${maneuver.id}_$_nativeManeuverGeometryGeneration',
            ),
            polygon: Polygon(
              outerRing: LinearRing(points: maneuver.arrow.outline),
              innerRings: const [],
            ),
            fillColor: const Color(NavigationMapStyle.arrowFill),
            strokeColor: Color(maneuver.arrow.traffic.outlineFor(dark: isDark)),
            strokeWidth: NavigationMapStyle.arrowOutlineWidth,
            zIndex: maneuver.primary ? 35 : 33,
          ),
        if (managedPoint != null &&
            managedAccuracy != null &&
            shouldShowUserLocationAccuracyCircle(
              accuracy: managedAccuracy,
              freshness: _userLocationFreshness,
            ))
          CircleMapObject(
            mapId: const MapObjectId('user_location_accuracy'),
            circle: Circle(center: managedPoint, radius: managedAccuracy),
            zIndex: 40,
            strokeColor: userLocationAccuracyStrokeColor,
            strokeWidth: userLocationAccuracyStrokeWidth,
            fillColor: userLocationAccuracyFillColor,
          ),
        if (managedPoint != null && _managedUserLocationIcon != null)
          PlacemarkMapObject(
            mapId: const MapObjectId('user_location_marker'),
            point: managedPoint,
            zIndex: 50,
            opacity: userLocationMarkerOpacity(_userLocationFreshness),
            direction: managedHeading,
            icon: _managedUserLocationIcon,
          ),
        if (navState != null && _navigationModel != null)
          PlacemarkMapObject(
            mapId: const MapObjectId('nav_arrow'),
            point: _navigationMarkerPoint ?? navState.currentPosition,
            direction: _visualNavigationHeading(navState),
            zIndex: 51,
            opacity: 1.0,
            icon: markerLights ? _navigationModel : _unlitNavigationModel,
          ),
        if (_destinationPinIcon != null && mapDestinationPoint != null)
          PlacemarkMapObject(
            mapId: const MapObjectId('destination_pin'),
            point: mapDestinationPoint,
            zIndex: 45,
            opacity: 1.0,
            icon: isDark ? _darkDestinationPinIcon : _destinationPinIcon,
          ),
      ];
    }

    final searchResultsVisible =
        {
          ParkingSearchView.loading,
          ParkingSearchView.results,
          ParkingSearchView.routeBuilding,
          ParkingSearchView.error,
        }.contains(parkingSearchState.view) &&
        !isNavigating &&
        routePreview == null;
    final searchDetailsVisible =
        parkingSearchState.view == ParkingSearchView.details &&
        !isNavigating &&
        routePreview == null;
    final selectedCandidateIndex = parkingSearchState.candidates.indexWhere(
      (candidate) => candidate.zoneId == selectedSearchZoneId,
    );
    final selectedCandidate = selectedCandidateIndex < 0
        ? null
        : parkingSearchState.candidates[selectedCandidateIndex];
    final selectedDetailZone = selectedSearchZoneId == null
        ? null
        : zones
                  .where((zone) => zone.zoneId == selectedSearchZoneId)
                  .firstOrNull ??
              _resultZonesById[selectedSearchZoneId] ??
              _zonesById[selectedSearchZoneId];
    final ordinaryDetailsVisible =
        _standaloneSelectedZone != null &&
        parkingSearchState.view == ParkingSearchView.hidden &&
        !isNavigating &&
        routePreview == null;
    final routeParkingVisible =
        _routeParkingPreview != null && !_activeAlternativesOpen;
    final displayedParkingZone = routeParkingVisible
        ? _latestParkingZone(_routeParkingPreview!)
        : ordinaryDetailsVisible
        ? _standaloneSelectedZone
        : null;
    final standaloneDetailsVisible = displayedParkingZone != null;
    final resultsPanelState = switch (parkingSearchState.view) {
      ParkingSearchView.loading => ParkingResultsPanelState.loading,
      ParkingSearchView.routeBuilding => ParkingResultsPanelState.routeBuilding,
      ParkingSearchView.error => ParkingResultsPanelState.error,
      _ => ParkingResultsPanelState.results,
    };
    final mediaQuery = MediaQuery.of(context);
    final viewportHeight = mediaQuery.size.height - mediaQuery.padding.vertical;
    final viewportWidth = mediaQuery.size.width - mediaQuery.padding.horizontal;
    final showWebManeuvers = kIsWeb && _showManeuvers(navState, viewportWidth);
    final maxDetailsPanelHeight = math.min(viewportHeight * 0.62, 470.0);
    final routePreviewVisible =
        routePreview != null && !isNavigating && _routeParkingPreview == null;
    final maxRoutePreviewPanelHeight = math.min(viewportHeight * 0.56, 390.0);
    final destinationCardVisible =
        destination != null &&
        !isNavigating &&
        !routePreviewVisible &&
        parkingSearchState.view == ParkingSearchView.hidden &&
        !standaloneDetailsVisible;
    final parkingFabVisible =
        destination == null &&
        !isNavigating &&
        !routePreviewVisible &&
        parkingSearchState.view == ParkingSearchView.hidden &&
        !standaloneDetailsVisible;
    final double mapPanelHeight = searchResultsVisible
        ? _searchPanelHeight
        : searchDetailsVisible || standaloneDetailsVisible
        ? _detailsPanelHeight
        : routePreviewVisible || choosingParkingRoute
        ? _routePreviewPanelHeight
        : isNavigating
        ? _navigationPanelHeight
        : destinationCardVisible
        ? _destinationPanelHeight
        : 0.0;
    final mapPanelBottom = destinationCardVisible ? 12.0 : 0.0;
    final mapControlsBottom = resolveMapControlsBottom(
      mapPanelHeight: mapPanelHeight,
      mapPanelBottom: mapPanelBottom,
      parkingFabVisible: parkingFabVisible,
      panelVisible: mapPanelHeight > 0,
    );
    final showZoomControls = shouldShowZoomControls(
      viewportHeight: viewportHeight,
      mapControlsBottom: mapControlsBottom + (isNavigating ? 60 : 0),
    );
    final zoomControlsBottom = resolveZoomControlsBottom(
      viewportHeight: viewportHeight,
      mapControlsBottom: mapControlsBottom + (isNavigating ? 60 : 0),
    );
    final showLowerMapControls = shouldShowLowerMapControls(
      viewportHeight: viewportHeight,
      mapControlsBottom: mapControlsBottom,
      forceVisible: destinationCardVisible || isNavigating,
    );
    final mapFocusMargins = routeParkingVisible
        ? _getCurrentMapMargins()
        : isNavigating
        ? _navigationMargins()
        : EdgeInsets.only(
            top: routePreviewVisible ? 112 : 88,
            right: 24,
            bottom: mapPanelHeight > 0
                ? mapPanelHeight + (routePreviewVisible ? 32 : 20)
                : 0,
            left: 24,
          );
    final nativeFocusRect = visibleMapFocusRect(
      viewport: Size(viewportWidth, viewportHeight),
      margins: mapFocusMargins,
      devicePixelRatio: mediaQuery.devicePixelRatio,
    );
    final bottomPanelKey = routePreviewVisible
        ? 'route_${routePreview.routeId}'
        : searchDetailsVisible
        ? 'search_detail'
        : standaloneDetailsVisible
        ? 'parking_detail_${displayedParkingZone.zoneId}'
        : searchResultsVisible
        ? 'search_results'
        : 'bottom_panel_hidden';

    return NavigationMapScaffold(
      isNavigating: isNavigating,
      body: SafeArea(
        child: Stack(
          children: [
            if (kIsWeb)
              ListenableBuilder(
                listenable: _webManeuversRevision,
                builder: (context, _) => WebMapView(
                  controller: _webMapController,
                  trafficVisible: trafficVisible,
                  navigationMarkerLights: markerLights,
                  zones: mapZones,
                  candidateIds: candidateIds,
                  selectedZoneId: selectedMarkerZoneId,
                  onZoneTap: _onZoneTap,
                  onMapTap: (point) {
                    if (point == null || !_selectRouteAt(point)) {
                      _onMapBackgroundTap();
                    }
                  },
                  alternativeRoutes: alternatives,
                  selectedRoute: selectedOption,
                  alternativeColor: alternativeColor,
                  route: isNavigating || choosingParkingRoute
                      ? null
                      : _routePolyline,
                  previewLines: choosingParkingRoute
                      ? parkingReplacementLines ??
                            (isNavigating ? const [] : _previewLines)
                      : isNavigating
                      ? (previewingCandidate
                            ? selectedOption!.prepared.fullLines
                            : const [])
                      : _previewLines,
                  navigationLines: isNavigating && !previewingCandidate
                      ? _navigationTailLines
                      : const [],
                  navigationLeadLines: isNavigating && !previewingCandidate
                      ? _navigationLeadLines
                      : const [],
                  navigationMotionPath: _navigationMotionPath,
                  navigationManeuvers: showWebManeuvers && !previewingCandidate
                      ? _maneuverArrows(navState, viewport)
                      : previewArrows,
                  navigationForecastPath: _navigationMotionPolicy.allowForecast
                      ? navState?.cursorForecast?.path ?? const []
                      : const [],
                  navigationForecastMs: _navigationMotionPolicy.allowForecast
                      ? navState?.cursorForecast?.duration.inMilliseconds ?? 0
                      : 0,
                  navigationFixId: navState?.fixId,
                  navigationBrakeIntensity: navState?.brakeLightIntensity ?? 0,
                  navigationHeadlightReach: navState?.headlightReach ?? 1,
                  navigationCorrectionMs:
                      _navigationMotionPolicy.correction.inMilliseconds,
                  navigationJitterMeters: _navigationMotionPolicy.jitterMeters,
                  navigationBodyRoll: _navigationBodyRoll,
                  navigationSignal: navState?.maneuverSignal,
                  navigationFollowing: _navigationFollowing && isNavigating,
                  activeRouteZoneId: navState?.zoneId ?? _activeRouteZoneId,
                  userLatitude: isNavigating ? null : _userPosition?.latitude,
                  userLongitude: isNavigating ? null : _userPosition?.longitude,
                  userHeading: isNavigating ? null : _currentUserHeading(),
                  userAccuracy: isNavigating ? null : _userPosition?.accuracy,
                  navigationLatitude: isNavigating
                      ? navState.currentPosition.latitude
                      : null,
                  navigationLongitude: isNavigating
                      ? navState.currentPosition.longitude
                      : null,
                  navigationHeading: navState?.hasMoved == true
                      ? navState!.heading
                      : _deviceHeading,
                  navigationHeadingUp:
                      _navigationFollowing && _navigationHeadingUp,
                  destinationLatitude: mapDestinationPoint?.latitude,
                  destinationLongitude: mapDestinationPoint?.longitude,
                  onDeviceHeading: _onDeviceHeading,
                  onCameraChanged: _onWebCameraChanged,
                  onError: (error) {
                    showErrorSnackBar(
                      context,
                      ref.read(l10nProvider).mapLoadError,
                      error: error,
                      s: ref.read(l10nProvider),
                      onRetry: _webMapController.retry,
                    );
                  },
                  onMapReady: () {
                    _webMapReady = true;
                    _startLocationTracking();
                    final readyDestination = ref.read(destinationProvider);
                    if (ref.read(navigationProvider) != null) {
                      _scheduleNavigationCamera();
                    } else if (readyDestination != null) {
                      unawaited(
                        _focusDestination(readyDestination, animate: false),
                      );
                    }
                    final camera = _webMapController.camera;
                    if (camera != null) {
                      _lastCameraTarget = Point(
                        latitude: camera.latitude,
                        longitude: camera.longitude,
                      );
                      _fetchWebZones(camera);
                    }
                  },
                ),
              )
            else
              YandexMap(
                mapObjects: staticMapObjects(),
                liveMapObjectsListenable: _dynamicMapRevision,
                liveMapObjectsBuilder: dynamicMapObjects,
                androidNavigationHandoffObjects: const [
                  MapObjectId('user_location_marker'),
                  MapObjectId('user_location_accuracy'),
                ],
                androidNavigationMarker: () {
                  final navState = ref.read(navigationProvider);
                  if (navState == null) return null;
                  return AndroidNavigationMarker(
                    point: _navigationMarkerPoint ?? navState.currentPosition,
                    heading: _visualNavigationHeading(navState),
                    lightsEnabled: markerLights,
                  );
                },
                nightModeEnabled: isDark,
                focusRect: nativeFocusRect,
                onMapCreated: (controller) async {
                  _mapController = controller;
                  _updateNativeTurnSignal(
                    ref.read(navigationProvider)?.maneuverSignal,
                  );
                  unawaited(
                    _applyTrafficLayer(
                      controller,
                      ref.read(settingsProvider).trafficLayerVisible,
                    ),
                  );
                  const fallback = Point(
                    latitude: 61.789114,
                    longitude: 34.359757,
                  );
                  await (_markerBitmapsFuture ??
                      _loadMarkerBitmaps(
                        MediaQuery.devicePixelRatioOf(context),
                      ));
                  if (!mounted) return;
                  await controller.toggleUserLayer(
                    visible: false,
                    headingEnabled: false,
                    autoZoomEnabled: false,
                  );
                  if (!mounted) return;
                  unawaited(_startAndroidHeadingTracking());
                  _startLocationTracking();
                  final readyDestination = ref.read(destinationProvider);
                  final initialTarget = readyDestination == null
                      ? fallback
                      : Point(
                          latitude: readyDestination.latitude,
                          longitude: readyDestination.longitude,
                        );
                  _lastCameraTarget = initialTarget;
                  await controller.moveCamera(
                    CameraUpdate.newCameraPosition(
                      CameraPosition(
                        target: initialTarget,
                        zoom: readyDestination == null ? 14 : 15,
                      ),
                    ),
                  );
                  _fetchZones();
                  if (ref.read(navigationProvider) != null) {
                    _scheduleNavigationCamera();
                  }
                },
                onCameraPositionChanged: _onCameraPositionChanged,
                onMapTap: (point) {
                  if (!_selectRouteAt(point)) _onMapBackgroundTap();
                },
              ),
            Positioned.fill(
              child: MapBottomPanelSwitcher(
                transitionKey: bottomPanelKey,
                child: bottomPanelKey == 'bottom_panel_hidden'
                    ? null
                    : searchResultsVisible
                    ? SizedBox.expand(
                        child: CandidatesSheet(
                          candidates: parkingSearchState.candidates,
                          zones: zones,
                          hasDestination: destination != null,
                          originLatitude: _userPosition?.latitude,
                          originLongitude: _userPosition?.longitude,
                          panelState: resultsPanelState,
                          lastViewedZoneId: parkingSearchState.lastViewedZoneId,
                          initialScrollOffset: parkingSearchState.scrollOffset,
                          onSelect: _openCandidateById,
                          onAction: _onCandidateAction,
                          onPanelHeightChanged: (height) {
                            if ((_searchPanelHeight - height).abs() < 1 ||
                                !mounted) {
                              return;
                            }
                            setState(() => _searchPanelHeight = height);
                          },
                          onScrollOffsetChanged: ref
                              .read(parkingSearchProvider.notifier)
                              .saveScrollOffset,
                          onClose: ref.read(routingProvider.notifier).reset,
                        ),
                      )
                    : searchDetailsVisible &&
                          (selectedDetailZone == null || _parkingDetailsLoading)
                    ? PointerInterceptor(
                        intercepting: kIsWeb,
                        child: Card(
                          child: Row(
                            children: [
                              BackButton(
                                onPressed: ref
                                    .read(parkingSearchProvider.notifier)
                                    .backToResults,
                              ),
                              const Padding(
                                padding: EdgeInsets.all(14),
                                child: SizedBox.square(
                                  dimension: 20,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      )
                    : searchDetailsVisible && selectedDetailZone != null
                    ? SizedBox(
                        width: double.infinity,
                        child: ConstrainedBox(
                          constraints: BoxConstraints(
                            maxHeight: maxDetailsPanelHeight,
                          ),
                          child: _PanelSizeReporter(
                            onSizeChanged: (height) {
                              if ((_detailsPanelHeight - height).abs() < 1 ||
                                  !mounted) {
                                return;
                              }
                              setState(() => _detailsPanelHeight = height);
                            },
                            child: PointerInterceptor(
                              intercepting: kIsWeb,
                              child: ParkingCardSheet(
                                zone: selectedDetailZone,
                                candidate: selectedCandidate,
                                resultIndex: selectedCandidateIndex,
                                resultCount:
                                    parkingSearchState.candidates.length,
                                onBack: () {
                                  ref
                                      .read(parkingSearchProvider.notifier)
                                      .backToResults();
                                },
                                onPrevious: selectedCandidateIndex > 0
                                    ? () => _openAdjacentCandidate(-1)
                                    : null,
                                onNext:
                                    selectedCandidateIndex >= 0 &&
                                        selectedCandidateIndex <
                                            parkingSearchState
                                                    .candidates
                                                    .length -
                                                1
                                    ? () => _openAdjacentCandidate(1)
                                    : null,
                                onBuildRoute: () => _buildRouteFromSearchCard(
                                  selectedDetailZone,
                                  selectedCandidate,
                                ),
                                onShare: (address) => _shareLink(
                                  parkingShareUri(selectedDetailZone.zoneId),
                                  '${s.parkingNumber}${selectedDetailZone.zoneId}',
                                  text: _parkingShareText(
                                    selectedDetailZone,
                                    address,
                                  ),
                                ),
                                onOpenExternal:
                                    selectedDetailZone.geometry.isEmpty
                                    ? null
                                    : () {
                                        final point = centroid(
                                          selectedDetailZone.geometry,
                                        );
                                        _openExternalMap(
                                          point.latitude,
                                          point.longitude,
                                        );
                                      },
                                originLatitude: _userPosition?.latitude,
                                originLongitude: _userPosition?.longitude,
                                onClose: ref
                                    .read(routingProvider.notifier)
                                    .reset,
                              ),
                            ),
                          ),
                        ),
                      )
                    : displayedParkingZone != null
                    ? SizedBox(
                        width: double.infinity,
                        child: ConstrainedBox(
                          constraints: BoxConstraints(
                            maxHeight: maxDetailsPanelHeight,
                          ),
                          child: _PanelSizeReporter(
                            onSizeChanged: (height) {
                              if ((_detailsPanelHeight - height).abs() < 1 ||
                                  !mounted) {
                                return;
                              }
                              setState(() => _detailsPanelHeight = height);
                            },
                            child: PointerInterceptor(
                              intercepting: kIsWeb,
                              child: ParkingCardSheet(
                                zone: displayedParkingZone,
                                onBuildRoute: routeParkingVisible
                                    ? displayedParkingZone.isActive
                                          ? _openParkingReplacementOptions
                                          : null
                                    : () => _buildRouteForZone(
                                        displayedParkingZone.zoneId,
                                      ),
                                onReturnToRoute: routeParkingVisible
                                    ? _closeRouteParkingPreview
                                    : null,
                                onShare: (address) => _shareLink(
                                  parkingShareUri(displayedParkingZone.zoneId),
                                  '${s.parkingNumber}'
                                  '${displayedParkingZone.zoneId}',
                                  text: _parkingShareText(
                                    displayedParkingZone,
                                    address,
                                  ),
                                ),
                                onOpenExternal:
                                    routeParkingVisible ||
                                        displayedParkingZone.geometry.isEmpty
                                    ? null
                                    : () {
                                        final point = centroid(
                                          displayedParkingZone.geometry,
                                        );
                                        _openExternalMap(
                                          point.latitude,
                                          point.longitude,
                                        );
                                      },
                                originLatitude: _userPosition?.latitude,
                                originLongitude: _userPosition?.longitude,
                                onClose: routeParkingVisible
                                    ? _closeRouteParkingPreview
                                    : _closeStandaloneParkingDetails,
                              ),
                            ),
                          ),
                        ),
                      )
                    : routePreviewVisible
                    ? SizedBox(
                        width: double.infinity,
                        child: ConstrainedBox(
                          constraints: BoxConstraints(
                            maxHeight: maxRoutePreviewPanelHeight,
                          ),
                          child: _PanelSizeReporter(
                            onSizeChanged: (height) {
                              if ((_routePreviewPanelHeight - height).abs() <
                                      1 ||
                                  !mounted) {
                                return;
                              }
                              setState(() => _routePreviewPanelHeight = height);
                            },
                            child: PointerInterceptor(
                              intercepting: kIsWeb,
                              child: RouteSelectionPanel(
                                options: _previewOptions,
                                selected: _selectedPreview,
                                previewWalkingDistanceMeters: routePreview
                                    .candidates
                                    .where(
                                      (candidate) =>
                                          candidate.zoneId ==
                                          routePreview.selectedZoneId,
                                    )
                                    .firstOrNull
                                    ?.distanceToDestinationMeters,
                                onSelect: _selectRouteOption,
                                onStart:
                                    routePreviewTarget == null ||
                                        _navBuilding ||
                                        _selectedPreview
                                                ?.route
                                                .hasValidGeometry !=
                                            true
                                    ? null
                                    : () => _startInAppNavigation(
                                        zoneId: routePreview.selectedZoneId,
                                        toLat: routePreviewTarget!.latitude,
                                        toLon: routePreviewTarget.longitude,
                                      ),
                                onClose: ref
                                    .read(routingProvider.notifier)
                                    .reset,
                              ),
                            ),
                          ),
                        ),
                      )
                    : const SizedBox.shrink(),
              ),
            ),
            // ─── Top bar ───────────────────────────────────────────────
            if (!isNavigating)
              PointerInterceptor(
                intercepting: kIsWeb,
                child: SafeArea(
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: Row(
                      children: [
                        Expanded(
                          child: GestureDetector(
                            onTap: _openSearch,
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 16,
                                vertical: 12,
                              ),
                              decoration: BoxDecoration(
                                color: Theme.of(context).colorScheme.surface,
                                borderRadius: BorderRadius.circular(12),
                                boxShadow: [
                                  BoxShadow(
                                    color: Colors.black.withValues(alpha: 0.1),
                                    blurRadius: 8,
                                  ),
                                ],
                              ),
                              child: Row(
                                children: [
                                  Icon(
                                    Icons.search,
                                    color: Theme.of(context).hintColor,
                                  ),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Text(
                                      destination?.name ?? s.searchPlaceholder,
                                      style: TextStyle(
                                        color: Theme.of(context).hintColor,
                                      ),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        _MapButton(
                          icon: Icons.filter_alt_outlined,
                          tooltip: s.filters,
                          onTap: () => _showFilters(context),
                        ),
                        const SizedBox(width: 4),
                        _MapButton(
                          icon: Icons.person_outlined,
                          tooltip: s.account,
                          onTap: () => context.push('/profile'),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            Positioned(
              right: 12,
              bottom: zoomControlsBottom,
              child: PointerInterceptor(
                intercepting: kIsWeb,
                child: AnimatedSwitcher(
                  duration: const Duration(milliseconds: 180),
                  child: showZoomControls
                      ? _ZoomControlGroup(
                          key: const ValueKey('zoom_controls'),
                          onZoomIn: _zoomIn,
                          onZoomOut: _zoomOut,
                          onZoomInHold: _zoomInContinuously,
                          onZoomOutHold: _zoomOutContinuously,
                        )
                      : const SizedBox.shrink(
                          key: ValueKey('zoom_controls_hidden'),
                        ),
                ),
              ),
            ),
            Positioned(
              right: 12,
              bottom: mapControlsBottom,
              child: PointerInterceptor(
                intercepting: kIsWeb,
                child: IgnorePointer(
                  ignoring: !showLowerMapControls,
                  child: AnimatedSwitcher(
                    duration: const Duration(milliseconds: 180),
                    transitionBuilder: (child, animation) => FadeTransition(
                      opacity: animation,
                      child: ScaleTransition(scale: animation, child: child),
                    ),
                    child: showLowerMapControls
                        ? Row(
                            key: const ValueKey('lower_map_controls'),
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.end,
                            children: [
                              const NavigationRecordingIndicator(),
                              AnimatedSwitcher(
                                duration: const Duration(milliseconds: 180),
                                child: _showCompass
                                    ? Padding(
                                        key: const ValueKey('compass_visible'),
                                        padding: const EdgeInsets.only(
                                          right: 8,
                                        ),
                                        child: ValueListenableBuilder<double>(
                                          valueListenable: _compassAzimuth,
                                          builder: (context, azimuth, _) =>
                                              MapCompassButton(
                                                azimuth: azimuth,
                                                onPressed: _resetNorth,
                                                tooltip: s.map,
                                              ),
                                        ),
                                      )
                                    : const SizedBox.shrink(
                                        key: ValueKey('compass_hidden'),
                                      ),
                              ),
                              Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  if (isNavigating) ...[
                                    _RoundMapControl(
                                      tooltip: isDark
                                          ? s.themeLight
                                          : s.themeDark,
                                      onTap: () => _toggleMapTheme(isDark),
                                      child: Icon(
                                        isDark
                                            ? Icons.light_mode_outlined
                                            : Icons.dark_mode_outlined,
                                      ),
                                    ),
                                    const SizedBox(height: 8),
                                  ],
                                  _RoundMapControl(
                                    onTap: _goToMyLocation,
                                    tooltip:
                                        isNavigating && _navigationFollowing
                                        ? (_navigationHeadingUp
                                              ? s.navigationHeadingUp
                                              : s.navigationNorthUp)
                                        : s.myLocation,
                                    child:
                                        isNavigating &&
                                            _navigationFollowing &&
                                            !_navigationHeadingUp
                                        ? const Icon(
                                            Icons.explore_outlined,
                                            size: 22,
                                          )
                                        : (isNavigating &&
                                                  _navigationFollowing ||
                                              _myLocationCameraMode ==
                                                  MyLocationCameraMode
                                                      .following)
                                        ? const LocationFollowIcon()
                                        : Transform.rotate(
                                            angle: math.pi / 4,
                                            child: Icon(
                                              Icons.navigation_rounded,
                                              size: 26,
                                              color:
                                                  _myLocationCameraMode ==
                                                      MyLocationCameraMode
                                                          .centered
                                                  ? const Color(0xFF1967D2)
                                                  : Theme.of(context)
                                                        .colorScheme
                                                        .onSurfaceVariant,
                                            ),
                                          ),
                                  ),
                                ],
                              ),
                            ],
                          )
                        : const SizedBox.shrink(
                            key: ValueKey('lower_map_controls_hidden'),
                          ),
                  ),
                ),
              ),
            ),
            // ─── Селектор времени: всегда левый край ──────────────
            if (parkingFabVisible)
              Positioned(
                bottom: bottomInset + 20,
                left: 16,
                child: PointerInterceptor(
                  intercepting: kIsWeb,
                  child: const TimeSelectorWidget(),
                ),
              ),
            // ─── FAB: всегда правый край ───────────────────────────
            if (parkingFabVisible)
              Positioned(
                bottom: bottomInset + 20,
                right: 16,
                child: PointerInterceptor(
                  intercepting: kIsWeb,
                  child: FloatingActionButton.extended(
                    heroTag: 'find_parking',
                    onPressed: isRoutingLoading ? null : _findParking,
                    backgroundColor: AppColors.primary,
                    icon: const Icon(Icons.local_parking, color: Colors.white),
                    label: Text(
                      isRoutingLoading ? s.searching : s.findParking,
                      style: const TextStyle(color: Colors.white),
                    ),
                  ),
                ),
              ),
            // ─── Карточка назначения ────────────────────────────────────
            Positioned(
              bottom: bottomInset + 12,
              left: 12,
              right: 12,
              child: MapBottomPanelSwitcher(
                transitionKey: 'destination_card',
                child: destinationCardVisible
                    ? PointerInterceptor(
                        intercepting: kIsWeb,
                        child: _PanelSizeReporter(
                          onSizeChanged: (height) {
                            if ((_destinationPanelHeight - height).abs() < 1 ||
                                !mounted) {
                              return;
                            }
                            setState(() => _destinationPanelHeight = height);
                          },
                          child: _DestinationCard(
                            destination: destination,
                            onShare: () => _shareLink(
                              destinationShareUri(
                                latitude: destination.latitude,
                                longitude: destination.longitude,
                                name: destination.name,
                              ),
                              destination.name ?? s.selectedPlace,
                            ),
                            onFindParking: isRoutingLoading
                                ? null
                                : _findParking,
                            onNavigate: () => _openExternalMap(
                              destination.latitude,
                              destination.longitude,
                              navigator: true,
                            ),
                            onNavigateInApp: () =>
                                _buildRouteForDestination(destination),
                            onClear: () {
                              ref.read(destinationProvider.notifier).state =
                                  null;
                              ref.read(routingProvider.notifier).reset();
                            },
                          ),
                        ),
                      )
                    : null,
              ),
            ),
            // ─── Loading indicators ─────────────────────────────────────
            if (isInitialZonesLoading)
              const Positioned(
                top: 100,
                left: 0,
                right: 0,
                child: Center(
                  child: SizedBox(
                    width: 24,
                    height: 24,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                ),
              ),
            if (isNavigating)
              Positioned(
                top: 8,
                left: 12,
                right: 12,
                child: Align(
                  alignment: Alignment.topCenter,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 520),
                    child: _PanelSizeReporter(
                      onSizeChanged: (height) {
                        if ((_navigationHeaderHeight - height).abs() < 1 ||
                            !mounted) {
                          return;
                        }
                        setState(() => _navigationHeaderHeight = height);
                        _scheduleNavigationCamera();
                      },
                      child: PointerInterceptor(
                        intercepting: kIsWeb,
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.center,
                          children: [
                            const Expanded(child: NavigationTurnCard()),
                            const SizedBox(width: 8),
                            const NavigationSpeed(),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            if (viewportHeight >= 290 || isNavigating)
              Positioned(
                key: const ValueKey('wifi_location_hint'),
                top: isNavigating ? _navigationHeaderHeight + 17 : 76,
                right: 12,
                child: PointerInterceptor(
                  intercepting: kIsWeb,
                  child: ValueListenableBuilder<LocationReliability>(
                    valueListenable: ref
                        .read(preferredLocationServiceProvider)
                        .reliability,
                    builder: (context, reliability, _) {
                      final settingsDisabled = _locationSettingsDisabled;
                      final fresh =
                          _userLocationFreshness ==
                          UserLocationFreshness.current;
                      return WifiLocationHint(
                        visible: true,
                        checkWifi: _usesManagedAndroidLocation,
                        hasUsableFix:
                            fresh && navState?.locationUncertain != true,
                        locating:
                            isNavigating || _routeBuilding || _navBuilding,
                        suspicious:
                            reliability == LocationReliability.suspicious,
                        networkDegraded:
                            reliability ==
                            LocationReliability.networkUnavailable,
                        networkProviderAvailable: () => ref
                            .read(preferredLocationServiceProvider)
                            .networkProviderAvailable,
                        accuracy: _userPosition?.accuracy,
                        servicesDisabled: settingsDisabled,
                        openSettings: !kIsWeb && settingsDisabled != null
                            ? (settingsDisabled
                                  ? Geolocator.openLocationSettings
                                  : Geolocator.openAppSettings)
                            : null,
                      );
                    },
                  ),
                ),
              ),
            if ((isNavigating && !routeParkingVisible) || choosingParkingRoute)
              Positioned(
                bottom: 0,
                left: 0,
                right: 0,
                child: PointerInterceptor(
                  intercepting: kIsWeb,
                  child: _PanelSizeReporter(
                    onSizeChanged: (height) {
                      if (!mounted) return;
                      if (choosingParkingRoute) {
                        if ((_routePreviewPanelHeight - height).abs() >= 1) {
                          setState(() => _routePreviewPanelHeight = height);
                        }
                      } else if ((_navigationPanelHeight - height).abs() >= 1) {
                        setState(() => _navigationPanelHeight = height);
                      }
                    },
                    child: _activeAlternativesOpen
                        ? ConstrainedBox(
                            constraints: BoxConstraints(
                              maxHeight: maxRoutePreviewPanelHeight,
                            ),
                            child: RouteSelectionPanel(
                              active: true,
                              options: _activeOptions,
                              selected: _selectedActiveOption,
                              loading: _activeAlternativesLoading,
                              error: navState?.locationUncertain == true
                                  ? s.navigationSignalLost
                                  : _activeAlternativesFailure
                                        ?.localizedMessage(s),
                              onRetry: choosingParkingRoute
                                  ? _openParkingReplacementOptions
                                  : _openActiveAlternatives,
                              onSelect: _selectRouteOption,
                              onStart: _selectedActiveOption == null
                                  ? null
                                  : _confirmActiveOption,
                              startLabel: choosingParkingRoute
                                  ? s.confirmParkingRoute
                                  : null,
                              onClose: choosingParkingRoute
                                  ? _cancelParkingReplacement
                                  : () => setState(_clearActiveAlternatives),
                            ),
                          )
                        : NavigationBottomBar(
                            onAlternatives: _openActiveAlternatives,
                            onFinish: () {
                              ref.read(navigationProvider.notifier).stop();
                              ref.read(routingProvider.notifier).reset();
                            },
                          ),
                  ),
                ),
              ),
            if (_navBuilding)
              Positioned.fill(
                child: PointerInterceptor(
                  intercepting: kIsWeb,
                  child: ColoredBox(
                    color: Colors.black.withValues(alpha: 0.3),
                    child: Center(
                      child: Card(
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 20,
                            vertical: 14,
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const SizedBox(
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              ),
                              const SizedBox(width: 12),
                              Text(s.startingNavigation),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            if (_routeBuilding &&
                !routePreviewVisible &&
                parkingSearchState.view != ParkingSearchView.loading &&
                parkingSearchState.view != ParkingSearchView.routeBuilding)
              Positioned(
                bottom: _destinationPanelHeight + 20,
                left: 12,
                right: 12,
                child: IgnorePointer(
                  child: Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 420),
                      child: Card(
                        child: RouteCalculationIndicator(
                          label: s.routeBuilding,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            if (isRoutingLoading &&
                !_routeBuilding &&
                parkingSearchState.view != ParkingSearchView.loading &&
                parkingSearchState.view != ParkingSearchView.routeBuilding)
              Positioned(
                top: 148,
                left: 0,
                right: 0,
                child: Center(
                  child: PointerInterceptor(
                    intercepting: kIsWeb,
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: Theme.of(context).colorScheme.surface,
                        borderRadius: BorderRadius.circular(20),
                        boxShadow: [
                          BoxShadow(
                            color: Colors.black.withValues(alpha: 0.1),
                            blurRadius: 8,
                          ),
                        ],
                      ),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 8,
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            ),
                            const SizedBox(width: 8),
                            Text(s.searching),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            const PwaInstallGuide(),
          ],
        ),
      ),
    );
  }
}

// ───────────────────────────────────────────────────────────────────────────

class _DestinationCard extends ConsumerStatefulWidget {
  const _DestinationCard({
    required this.destination,
    required this.onShare,
    required this.onFindParking,
    required this.onNavigate,
    required this.onNavigateInApp,
    required this.onClear,
  });

  final Destination destination;
  final VoidCallback onShare;
  final VoidCallback? onFindParking;
  final VoidCallback onNavigate;
  final VoidCallback onNavigateInApp;
  final VoidCallback onClear;

  @override
  ConsumerState<_DestinationCard> createState() => _DestinationCardState();
}

class _DestinationCardState extends ConsumerState<_DestinationCard> {
  @override
  Widget build(BuildContext context) {
    final s = ref.watch(l10nProvider);
    final theme = Theme.of(context);
    final original = widget.destination.name;
    final name = original?.trim().isNotEmpty == true ? original : null;
    final address = widget.destination.address;

    Future<void> copyText(String value) async {
      await Clipboard.setData(ClipboardData(text: value));
      if (!context.mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text(s.copiedToClipboard),
            duration: const Duration(seconds: 2),
            behavior: SnackBarBehavior.floating,
          ),
        );
    }

    Widget copyRegion(String? value, Widget child) {
      if (value == null) return child;
      final highlight = theme.colorScheme.onSurface.withValues(alpha: .10);
      return Semantics(
        hint: s.copy,
        child: InkWell(
          onLongPress: () => copyText(value),
          onTap: kIsWeb ? () => copyText(value) : null,
          onSecondaryTap: kIsWeb ? () => copyText(value) : null,
          splashFactory: NoSplash.splashFactory,
          highlightColor: highlight,
          focusColor: highlight,
          child: child,
        ),
      );
    }

    return Align(
      alignment: Alignment.bottomCenter,
      heightFactor: 1,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 520),
        child: Material(
          color: theme.colorScheme.surface,
          elevation: 4,
          borderRadius: BorderRadius.circular(22),
          clipBehavior: Clip.antiAlias,
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.sizeOf(context).height * .72,
            ),
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(16, 10, 12, 8),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const SizedBox(height: 4),
                            copyRegion(
                              name,
                              Padding(
                                padding: const EdgeInsets.symmetric(
                                  vertical: 4,
                                  horizontal: 3,
                                ),
                                child: _PlaceTitle(name ?? s.selectedPlace),
                              ),
                            ),
                            if (address != null && address.trim().isNotEmpty)
                              copyRegion(
                                address,
                                Padding(
                                  padding: const EdgeInsets.only(
                                    left: 3,
                                    top: 2,
                                    bottom: 8,
                                  ),
                                  child: Text(
                                    address,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: theme.textTheme.bodyMedium?.copyWith(
                                      color: theme.colorScheme.onSurfaceVariant,
                                    ),
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                      IconButton(
                        key: const Key('destination_share'),
                        tooltip: s.share,
                        onPressed: widget.onShare,
                        icon: const Icon(Icons.share_outlined),
                      ),
                      IconButton(
                        tooltip: s.close,
                        onPressed: widget.onClear,
                        icon: const Icon(Icons.close),
                      ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  LayoutBuilder(
                    builder: (context, constraints) {
                      final style = ButtonStyle(
                        minimumSize: const WidgetStatePropertyAll(Size(0, 48)),
                        padding: const WidgetStatePropertyAll(
                          EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                        ),
                      );
                      final parking = FilledButton.icon(
                        style: style,
                        onPressed: widget.onFindParking,
                        icon: const Icon(Icons.local_parking),
                        label: Text(
                          s.placeFindParking,
                          textAlign: TextAlign.center,
                        ),
                      );
                      final route = OutlinedButton.icon(
                        style: style,
                        onPressed: widget.onNavigateInApp,
                        icon: const Icon(Icons.alt_route),
                        label: Text(s.placeRoute, textAlign: TextAlign.center),
                      );
                      if (constraints.maxWidth <
                          270 * MediaQuery.textScalerOf(context).scale(1)) {
                        return Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [parking, const SizedBox(height: 6), route],
                        );
                      }
                      return Row(
                        children: [
                          Expanded(flex: 3, child: parking),
                          const SizedBox(width: 8),
                          Expanded(flex: 2, child: route),
                        ],
                      );
                    },
                  ),
                  Row(
                    children: [
                      Expanded(
                        child: Align(
                          alignment: AlignmentDirectional.centerStart,
                          child: TextButton(
                            onPressed: widget.onNavigate,
                            child: Text(
                              kIsWeb
                                  ? s.openInYandexMaps
                                  : s.openInYandexNavigator,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _PlaceTitle extends StatelessWidget {
  const _PlaceTitle(this.title);

  final String title;

  @override
  Widget build(BuildContext context) {
    final style = Theme.of(
      context,
    ).textTheme.titleLarge!.copyWith(fontWeight: FontWeight.w700);
    final direction = Directionality.of(context);
    final scaler = MediaQuery.textScalerOf(context);
    return LayoutBuilder(
      builder: (context, constraints) {
        final preferredSize = style.fontSize!;
        final minimumSize = math.min(preferredSize, 17.0);
        final painter = TextPainter(
          textDirection: direction,
          textScaler: scaler,
          maxLines: 3,
          locale: Localizations.localeOf(context),
        );
        var size = preferredSize;
        while (size > minimumSize) {
          painter.text = TextSpan(
            text: title,
            style: style.copyWith(fontSize: size),
          );
          painter.layout(maxWidth: constraints.maxWidth);
          if (!painter.didExceedMaxLines) break;
          size = math.max(minimumSize, size - 1);
        }
        painter.dispose();
        return Text(
          title,
          maxLines: 3,
          overflow: TextOverflow.ellipsis,
          style: style.copyWith(fontSize: size),
        );
      },
    );
  }
}

// ───────────────────────────────────────────────────────────────────────────

class _PanelSizeReporter extends StatefulWidget {
  const _PanelSizeReporter({required this.child, required this.onSizeChanged});

  final Widget child;
  final ValueChanged<double> onSizeChanged;

  @override
  State<_PanelSizeReporter> createState() => _PanelSizeReporterState();
}

class _PanelSizeReporterState extends State<_PanelSizeReporter> {
  double? _lastHeight;
  bool _scheduled = false;

  void _reportSize() {
    if (_scheduled) return;
    _scheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scheduled = false;
      if (!mounted) return;
      final height = context.size?.height;
      if (height == null || height <= 0 || height == _lastHeight) return;
      _lastHeight = height;
      widget.onSizeChanged(height);
    });
  }

  @override
  Widget build(BuildContext context) {
    _reportSize();
    return NotificationListener<SizeChangedLayoutNotification>(
      onNotification: (_) {
        _reportSize();
        return false;
      },
      child: SizeChangedLayoutNotifier(child: widget.child),
    );
  }
}

// ───────────────────────────────────────────────────────────────────────────

class _MapButton extends StatelessWidget {
  const _MapButton({
    required this.icon,
    required this.onTap,
    required this.tooltip,
  });

  final IconData icon;
  final VoidCallback onTap;
  final String tooltip;

  @override
  Widget build(BuildContext context) {
    final button = Material(
      color: Theme.of(context).colorScheme.surface,
      elevation: 3,
      shadowColor: Colors.black.withValues(alpha: 0.22),
      shape: const CircleBorder(),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: SizedBox.square(
          dimension: 48,
          child: Center(
            child: Icon(
              icon,
              size: 25,
              color: Theme.of(context).colorScheme.onSurface,
            ),
          ),
        ),
      ),
    );
    return Semantics(
      button: true,
      label: tooltip,
      child: Tooltip(message: tooltip, child: button),
    );
  }
}

// ───────────────────────────────────────────────────────────────────────────

class _ZoomControlGroup extends StatelessWidget {
  const _ZoomControlGroup({
    super.key,
    required this.onZoomIn,
    required this.onZoomOut,
    required this.onZoomInHold,
    required this.onZoomOutHold,
  });

  final VoidCallback onZoomIn;
  final VoidCallback onZoomOut;
  final VoidCallback onZoomInHold;
  final VoidCallback onZoomOutHold;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: mapControlSurfaceColor(context),
      elevation: 3,
      shadowColor: Colors.black.withValues(alpha: 0.22),
      borderRadius: BorderRadius.circular(16),
      clipBehavior: Clip.antiAlias,
      child: SizedBox(
        width: 52,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            _ZoomButton(
              icon: Icons.add_rounded,
              tooltip: '+',
              onTap: onZoomIn,
              onHoldTick: onZoomInHold,
            ),
            Divider(
              height: 1,
              indent: 10,
              endIndent: 10,
              color: mapControlDividerColor(context),
            ),
            _ZoomButton(
              icon: Icons.remove_rounded,
              tooltip: '−',
              onTap: onZoomOut,
              onHoldTick: onZoomOutHold,
            ),
          ],
        ),
      ),
    );
  }
}

class _ZoomButton extends StatefulWidget {
  const _ZoomButton({
    required this.icon,
    required this.tooltip,
    required this.onTap,
    required this.onHoldTick,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;
  final VoidCallback onHoldTick;

  @override
  State<_ZoomButton> createState() => _ZoomButtonState();
}

class _ZoomButtonState extends State<_ZoomButton> {
  static const _holdStartDelay = Duration(milliseconds: 500);
  static const _holdTickInterval = Duration(milliseconds: 55);

  Timer? _holdStartTimer;
  Timer? _holdTickTimer;
  int? _activePointer;
  bool _holdActive = false;
  bool _pointerInside = false;

  void _handlePointerDown(PointerDownEvent event) {
    if (_activePointer != null) return;
    _activePointer = event.pointer;
    _pointerInside = true;
    _holdActive = false;
    _holdStartTimer?.cancel();
    _holdStartTimer = Timer(_holdStartDelay, _startHoldTicks);
  }

  void _handlePointerMove(PointerMoveEvent event) {
    if (event.pointer != _activePointer) return;
    final box = context.findRenderObject() as RenderBox?;
    if (box == null) return;
    final local = box.globalToLocal(event.position);
    final inside =
        local.dx >= 0 &&
        local.dy >= 0 &&
        local.dx <= box.size.width &&
        local.dy <= box.size.height;
    if (!inside) _cancelPointer();
  }

  void _handlePointerUp(PointerUpEvent event) {
    if (event.pointer != _activePointer) return;
    final wasHolding = _holdActive;
    final wasInside = _pointerInside;
    _cancelPointer();
    if (!wasHolding && wasInside) widget.onTap();
  }

  void _handlePointerCancel(PointerCancelEvent event) {
    if (event.pointer == _activePointer) _cancelPointer();
  }

  void _startHoldTicks() {
    if (_activePointer == null || _holdActive) return;
    _holdActive = true;
    widget.onHoldTick();
    _holdTickTimer = Timer.periodic(
      _holdTickInterval,
      (_) => widget.onHoldTick(),
    );
  }

  void _cancelPointer() {
    _holdStartTimer?.cancel();
    _holdStartTimer = null;
    _holdTickTimer?.cancel();
    _holdTickTimer = null;
    _activePointer = null;
    _holdActive = false;
    _pointerInside = false;
  }

  @override
  void dispose() {
    _cancelPointer();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    label: widget.tooltip,
    child: Listener(
      behavior: HitTestBehavior.opaque,
      onPointerDown: _handlePointerDown,
      onPointerMove: _handlePointerMove,
      onPointerUp: _handlePointerUp,
      onPointerCancel: _handlePointerCancel,
      child: SizedBox(
        width: 52,
        height: 48,
        child: Icon(
          widget.icon,
          size: 27,
          color: Theme.of(context).colorScheme.onSurface,
        ),
      ),
    ),
  );
}

class _RoundMapControl extends StatelessWidget {
  const _RoundMapControl({
    required this.onTap,
    required this.tooltip,
    required this.child,
  });

  final VoidCallback onTap;
  final String tooltip;
  final Widget child;

  @override
  Widget build(BuildContext context) => Tooltip(
    message: tooltip,
    child: Semantics(
      button: true,
      label: tooltip,
      child: Material(
        color: mapControlSurfaceColor(context),
        elevation: 3,
        shadowColor: Colors.black.withValues(alpha: 0.22),
        shape: const CircleBorder(),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: SizedBox.square(dimension: 52, child: Center(child: child)),
        ),
      ),
    ),
  );
}

// ───────────────────────────────────────────────────────────────────────────

class _FiltersSheet extends ConsumerWidget {
  const _FiltersSheet();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(l10nProvider);
    final filters = ref.watch(filtersProvider);
    final notifier = ref.read(filtersProvider.notifier);
    final hasPayLimit = filters.maxPayPerHour != null;
    final payValue = (filters.maxPayPerHour ?? 200).clamp(0, 500);

    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.75,
      maxChildSize: 0.95,
      builder: (_, controller) => Container(
        decoration: BoxDecoration(
          color: Theme.of(context).colorScheme.surface,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
        ),
        child: ListView(
          controller: controller,
          padding: EdgeInsets.fromLTRB(
            20,
            12,
            20,
            MediaQuery.of(context).padding.bottom + 24,
          ),
          children: [
            Center(
              child: Container(
                width: 40,
                height: 4,
                decoration: BoxDecoration(
                  color: Colors.grey[300],
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
            const SizedBox(height: 16),
            Row(
              children: [
                Expanded(
                  child: Text(
                    s.filters,
                    style: const TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
                TextButton(onPressed: notifier.reset, child: Text(s.reset)),
              ],
            ),
            SwitchListTile(
              title: Text(s.hideFull),
              value: filters.hideNoFreeSpots,
              onChanged: (_) => notifier.toggleHideNoFreeSpots(),
            ),
            SwitchListTile(
              title: Text(s.hidePrivate),
              value: filters.hidePrivate,
              onChanged: (_) => notifier.toggleHidePrivate(),
            ),
            SwitchListTile(
              title: Text(s.hideInaccessible),
              value: filters.hideInaccessible,
              onChanged: (_) => notifier.toggleHideInaccessible(),
            ),
            SwitchListTile(
              title: Text(s.hideInactive),
              value: filters.hideInactive,
              onChanged: (_) => notifier.toggleHideInactive(),
            ),
            const Divider(),
            Text(
              s.minConfidence,
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 4),
            Text(
              '${(filters.minConfidence * 100).round()}%',
              style: TextStyle(
                color: Theme.of(context).hintColor,
                fontWeight: FontWeight.w500,
              ),
            ),
            Slider(
              value: filters.minConfidence,
              min: 0,
              max: 1,
              divisions: 20,
              label: '${(filters.minConfidence * 100).round()}%',
              onChanged: notifier.setMinConfidence,
            ),
            const Divider(),
            SwitchListTile(
              title: Text(s.limitPrice),
              value: hasPayLimit,
              onChanged: (value) {
                notifier.setMaxPay(value ? 200 : null);
              },
            ),
            if (hasPayLimit)
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '$payValue ₽/${s.hourSign}',
                    style: TextStyle(
                      color: Theme.of(context).hintColor,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                  Slider(
                    value: payValue.toDouble(),
                    min: 0,
                    max: 500,
                    divisions: 20,
                    label: '$payValue ₽/${s.hourSign}',
                    onChanged: (value) => notifier.setMaxPay(value.round()),
                  ),
                ],
              ),
            const Divider(),
            Text(
              s.minFreeSpots,
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 4),
            Text(
              filters.minFreeCount == 0 ? s.any : '${filters.minFreeCount}+',
              style: TextStyle(
                color: Theme.of(context).hintColor,
                fontWeight: FontWeight.w500,
              ),
            ),
            Slider(
              value: filters.minFreeCount.toDouble(),
              min: 0,
              max: 20,
              divisions: 20,
              label: filters.minFreeCount == 0
                  ? s.any
                  : '${filters.minFreeCount}+',
              onChanged: (v) => notifier.setMinFreeCount(v.round()),
            ),
            const Divider(),
            Text(
              s.locationType,
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 8),
            for (final entry in {
              'street': s.street,
              'yard': s.yard,
              'open_lot': s.openLot,
              'underground': s.underground,
              'multilevel': s.multilevel,
            }.entries)
              CheckboxListTile(
                title: Text(entry.value),
                value: !filters.hiddenLocationTypes.contains(entry.key),
                onChanged: (_) => notifier.toggleLocationType(entry.key),
                dense: true,
              ),
            const SizedBox(height: 16),
            FilledButton(
              onPressed: () => Navigator.pop(context),
              child: Text(s.apply),
            ),
          ],
        ),
      ),
    );
  }
}
