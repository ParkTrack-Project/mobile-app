import 'dart:async';
import 'dart:js_interop';

import 'package:geolocator/geolocator.dart';
import 'package:web/web.dart' as web;

import 'navigation_trace.dart';

Stream<Position> watchBrowserLocation() {
  final geolocation = web.window.navigator.geolocation;
  late final StreamController<Position> controller;
  int? watchId;
  bool? available;
  void updateAvailability(bool value) {
    if (available == value) return;
    available = value;
    NavigationTrace.sink?.call('provider', {
      'source': 'browser',
      'available': value,
    }, false);
  }

  controller = StreamController<Position>(
    onListen: () {
      watchId = geolocation.watchPosition(
        ((web.GeolocationPosition update) {
          updateAvailability(true);
          final coords = update.coords;
          controller.add(
            Position(
              latitude: coords.latitude,
              longitude: coords.longitude,
              timestamp: DateTime.fromMillisecondsSinceEpoch(update.timestamp),
              accuracy: coords.accuracy,
              altitude: coords.altitude ?? 0,
              altitudeAccuracy: coords.altitudeAccuracy ?? 0,
              heading: coords.heading ?? -1,
              headingAccuracy: 0,
              speed: coords.speed ?? -1,
              speedAccuracy: 0,
            ),
          );
        }).toJS,
        ((web.GeolocationPositionError error) {
          updateAvailability(false);
          if (error.code == 1) {
            controller.addError(const PermissionDeniedException(null));
          }
        }).toJS,
        web.PositionOptions(enableHighAccuracy: false, maximumAge: 0),
      );
    },
    onCancel: () {
      if (watchId case final id?) geolocation.clearWatch(id);
    },
  );
  return controller.stream;
}
