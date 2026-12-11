import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../services/navigation_trace.dart';

enum YandexTarget { maps, navigator }

enum ExternalLaunchFailure { missing, unsupported, failed }

class YandexLaunchException implements Exception {
  const YandexLaunchException(this.target, this.failure);
  final YandexTarget target;
  final ExternalLaunchFailure failure;
}

Future<void> launchYandexApp(Uri uri) async {
  final target = switch (uri.scheme) {
    'yandexmaps' => YandexTarget.maps,
    'yandexnavi' => YandexTarget.navigator,
    _ => throw const YandexLaunchException(
      YandexTarget.maps,
      ExternalLaunchFailure.unsupported,
    ),
  };
  ExternalLaunchFailure? failure;
  try {
    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
      const channel = MethodChannel('com.parktrack.mobile/external_navigation');
      final result = await channel.invokeMethod<String>('open', uri.toString());
      failure = switch (result) {
        'opened' => null,
        'missing' => ExternalLaunchFailure.missing,
        'unsupported' => ExternalLaunchFailure.unsupported,
        _ => ExternalLaunchFailure.failed,
      };
    } else if (!await canLaunchUrl(uri)) {
      failure = ExternalLaunchFailure.unsupported;
    } else if (!await _launchUrl(uri, LaunchMode.externalApplication)) {
      failure = ExternalLaunchFailure.failed;
    }
  } on PlatformException {
    failure = ExternalLaunchFailure.failed;
  }
  NavigationTrace.sink?.call('route', {
    'operation': 'external_${target.name}',
    'status': failure == null ? 'opened' : 'failed',
    'failure': failure?.name,
  }, false);
  if (failure != null) throw YandexLaunchException(target, failure);
}

typedef CanLaunchExternalUri = Future<bool> Function(Uri uri);
typedef LaunchExternalUri =
    Future<bool> Function(Uri uri, LaunchMode launchMode);

Future<void> openYandexNavigatorRoute(double latitude, double longitude) async {
  _validateCoordinates(latitude, longitude);
  if (!kIsWeb) {
    final navigator = Uri(
      scheme: 'yandexnavi',
      host: 'build_route_on_map',
      queryParameters: {
        'lat_to': '$latitude',
        'lon_to': '$longitude',
        'appmetrica_tracking_id': '1178268795219767552',
      },
    );
    return launchYandexApp(navigator);
  }
  await openYandexMapsRoute(latitude, longitude);
}

Uri buildYandexMapsRouteUri(double latitude, double longitude) {
  _validateCoordinates(latitude, longitude);
  return Uri(
    scheme: 'yandexmaps',
    host: 'maps.yandex.ru',
    path: '/',
    queryParameters: {'rtext': '~$latitude,$longitude', 'rtt': 'auto'},
  );
}

Uri buildYandexMapsWebRouteUri(double latitude, double longitude) {
  _validateCoordinates(latitude, longitude);
  return Uri.https('yandex.ru', '/maps/', {
    'rtext': '~$latitude,$longitude',
    'rtt': 'auto',
  });
}

Future<void> openYandexMapsRoute(
  double latitude,
  double longitude, {
  CanLaunchExternalUri canLaunch = canLaunchUrl,
  LaunchExternalUri launch = _launchUrl,
  bool reportMissingApp = false,
}) async {
  final appUri = buildYandexMapsRouteUri(latitude, longitude);
  if (reportMissingApp && !kIsWeb) {
    return launchYandexApp(appUri);
  }
  if (await canLaunch(appUri) &&
      await launch(appUri, LaunchMode.externalApplication)) {
    return;
  }

  final webUri = buildYandexMapsWebRouteUri(latitude, longitude);
  if (await launch(webUri, LaunchMode.externalApplication)) return;
  throw StateError('Could not open Yandex Maps');
}

Future<void> openYandexMapsUrl(String url) async {
  final uri = Uri.tryParse(url);
  if (uri != null && !kIsWeb) {
    return launchYandexApp(uri);
  }
  final fallback = Uri.https('yandex.ru', '/maps/');
  if (await launchUrl(fallback, mode: LaunchMode.externalApplication)) return;
  throw StateError('Could not open Yandex Maps');
}

Future<bool> _launchUrl(Uri uri, LaunchMode launchMode) =>
    launchUrl(uri, mode: launchMode);

void _validateCoordinates(double latitude, double longitude) {
  if (!latitude.isFinite ||
      !longitude.isFinite ||
      latitude < -90 ||
      latitude > 90 ||
      longitude < -180 ||
      longitude > 180) {
    throw ArgumentError('Invalid destination coordinates');
  }
}
