import 'package:flutter/widgets.dart';

/// The device asks for less motion: Android's "Remove animations", iOS's "Reduce Motion", the system's or the browser's
/// own setting elsewhere
bool reducedMotion(BuildContext context) =>
    MediaQuery.disableAnimationsOf(context) || View.of(context).platformDispatcher.accessibilityFeatures.reduceMotion;
