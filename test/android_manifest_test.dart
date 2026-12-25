import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test("no other app starts the widgets' refresh: their receivers are closed", () {
    final manifest = File('android/app/src/main/AndroidManifest.xml').readAsStringSync();
    final receivers = [for (final match in RegExp('<receiver[^>]*>').allMatches(manifest)) match[0]!];

    expect(receivers, hasLength(greaterThanOrEqualTo(3)));
    expect(receivers, everyElement(contains('android:exported="false"')));
  });
}
