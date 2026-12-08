import 'package:flutter/foundation.dart';

bool get mapTrafficSupported =>
    defaultTargetPlatform == TargetPlatform.android ||
    defaultTargetPlatform == TargetPlatform.iOS;
