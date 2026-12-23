import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Android only inflates in a home screen widget the views it marks for it (`@RemoteView`): with any other one, a plain
/// `View` used as a spacer for instance, the launcher shows "Can't load widget" and nothing else fails.
void main() {
  const allowed = {
    'FrameLayout', 'LinearLayout', 'RelativeLayout', 'GridLayout', // layouts
    'TextView', 'ImageView', 'ImageButton', 'Button', 'ProgressBar', 'Chronometer', 'ViewFlipper', 'ListView', 'GridView',
  };
  final layouts = Directory('android/app/src/main/res/layout')
      .listSync()
      .whereType<File>()
      .where((file) => RegExp(r'/(next_departures|lines_traffic)\w*\.xml$').hasMatch(file.path.replaceAll(r'\', '/')))
      .toList();

  test("the home screen widgets' layouts only have views Android allows there", () {
    expect(layouts, hasLength(greaterThan(8)));
    for (final file in layouts) {
      final text = file.readAsStringSync().replaceAll(RegExp(r'<!--.*?-->', dotAll: true), '');
      final views = {for (final tag in RegExp(r'<([A-Za-z][\w.]*)').allMatches(text)) tag[1]!};
      expect(views.difference(allowed), isEmpty, reason: file.path);
    }
  });
}
