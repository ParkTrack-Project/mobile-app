import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

class NavigationMapScaffold extends StatelessWidget {
  const NavigationMapScaffold({
    super.key,
    required this.isNavigating,
    required this.body,
  });

  final bool isNavigating;
  final Widget body;

  @override
  Widget build(BuildContext context) {
    final android = !kIsWeb && defaultTargetPlatform == TargetPlatform.android;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final blackBars = android && isNavigating && !dark;
    // On edge-to-edge Android the system bars can ignore their color settings.
    // Paint behind the transparent bars and keep the map inside its SafeArea.
    final scaffold = Scaffold(
      backgroundColor: blackBars ? Colors.black : null,
      body: body,
    );
    if (!android) return scaffold;

    final iconBrightness = dark || blackBars
        ? Brightness.light
        : Brightness.dark;
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        statusBarIconBrightness: iconBrightness,
        systemStatusBarContrastEnforced: false,
        systemNavigationBarColor: Colors.transparent,
        systemNavigationBarDividerColor: Colors.transparent,
        systemNavigationBarIconBrightness: iconBrightness,
        systemNavigationBarContrastEnforced: !blackBars,
      ),
      child: scaffold,
    );
  }
}
