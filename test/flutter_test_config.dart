import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// Loads the bundled Inter weights before each test file: the tests don't load the fonts of `pubspec.yaml` themselves. A
/// font loaded while texts are on screen has the engine say the fonts changed, and since Flutter 3.50 the relayout that
/// follows is a frame callback: a test ending before the next frame fails with "An animation is still running".
Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  TestWidgetsFlutterBinding.ensureInitialized();
  final inter = FontLoader('Inter');
  for (final weight in ['Regular', 'Medium', 'SemiBold']) {
    inter.addFont(rootBundle.load('assets/fonts/Inter-$weight.ttf'));
  }
  await inter.load();
  await testMain();
}
