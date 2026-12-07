import 'package:web/web.dart' as web;

bool get mapTrafficSupported =>
    web.document
        .querySelector('meta[name="yandex-traffic-layer"]')
        ?.getAttribute('content') ==
    'enabled';
