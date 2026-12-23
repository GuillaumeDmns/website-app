import 'dart:io';

import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:website_app/app/theme.dart';

void main() {
  test('the web page loads no file of another site itself, and MapLibre at exact versions', () {
    final page = File('web/index.html').readAsStringSync();
    final external = RegExp(r'<(script|link)\b[^>]*\b(?:src|href)="https?://[^"]+"[^>]*>', dotAll: true)
        .allMatches(page)
        .map((tag) => tag.group(0)!)
        .where((tag) => tag.startsWith('<script') || tag.contains('rel="stylesheet"'))
        .toList();
    expect(external, isEmpty);

    // The package maplibre loads maplibre-gl-js and PMTiles from jsDelivr: a version, never a range ("^6.0.0" by
    // default), so that a new release only comes with a change of the page
    for (final option in ['maplibreGlVersion', 'pmtilesVersion']) {
      expect(page, contains(RegExp("$option: '\\d+\\.\\d+\\.\\d+'")), reason: option);
    }
    expect(page, isNot(contains('maplibreGlBaseUrl')));
  });

  test("the page waits in the app's colors, until its first frame", () {
    final page = File('web/index.html').readAsStringSync();
    String css(Color color) => '#${(color.toARGB32() & 0xFFFFFF).toRadixString(16).padLeft(6, '0').toUpperCase()}';
    expect(page, contains('background-color: ${css(AppTheme.lightPage)}'));
    expect(page, contains(RegExp('prefers-color-scheme: dark[^}]*background-color: ${css(AppTheme.darkPage)}')));
    expect(page, contains("addEventListener('flutter-first-frame'"));
    // Its icon is a file of the app
    expect(File('web/${RegExp(r'<img src="([^"]+)"').firstMatch(page)![1]}').existsSync(), isTrue);

    // Android's window before the first frame too
    for (final (folder, color) in [('values', AppTheme.lightPage), ('values-night', AppTheme.darkPage)]) {
      final colors = File('android/app/src/main/res/$folder/colors.xml').readAsStringSync();
      expect(colors, contains('<color name="page">#FF${css(color).substring(1)}</color>'));
    }
  });

  test('the web page names the app and links its privacy policy without JavaScript', () {
    // Google checks the OAuth consent screen's home page (app.guillaumedamiens.com): the app's name, its privacy policy
    final page = File('web/index.html').readAsStringSync();
    expect(page, contains("<title>Nav'</title>"));
    final noscript = RegExp(r'<noscript>(.*?)</noscript>', dotAll: true).firstMatch(page)?.group(1);
    expect(noscript, isNotNull);
    expect(noscript, contains("Nav'"));
    // The plain page of the legal notice (tool/legal_pages.dart), readable without JavaScript too
    expect(noscript, contains('href="/legal/privacy.html"'));
  });
}
