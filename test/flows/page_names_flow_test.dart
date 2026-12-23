import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:website_app/app/page_names.dart';
import 'package:website_app/app/routes.dart';
import 'package:website_app/l10n/l10n.dart';

import '../support/samples.dart';
import '../support/standard_backend.dart';
import '../support/test_app.dart';

void main() {
  /// What the window (the browser's tab) was last named
  List<String> windowNames(WidgetTester tester) {
    final names = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'SystemChrome.setApplicationSwitcherDescription') {
        names.add((call.arguments as Map)['label'] as String);
      }
      return null;
    });
    return names;
  }

  testWidgets("on the web, the page on screen names the browser's tab, without a request more", (tester) async {
    final names = windowNames(tester);
    final backend = standardBackend();
    await pumpApp(tester, backend, overrides: [pagesNameWindowProvider.overrideWithValue(true)]);
    final app = currentL10n.appTitle;
    expect(names.last, app);

    final router = GoRouter.of(tester.element(find.byType(Scaffold).first));
    router.push(Routes.stop(chatelet.id));
    await settle(tester);
    expect(names.last, 'Châtelet · $app');
    router.push(Routes.line(metro1.id, at: chatelet.id));
    await settle(tester);
    expect(names.last, '${metro1.label} · $app');
    router.push(Routes.traffic);
    await settle(tester);
    expect(names.last, '${currentL10n.trafficTitle} · $app');

    // Back: each page its name again, the home page the app's
    router.pop();
    await settle(tester);
    expect(names.last, '${metro1.label} · $app');
    router.pop();
    await settle(tester);
    expect(names.last, 'Châtelet · $app');
    router.pop();
    await settle(tester);
    expect(names.last, app);

    expect(backend.requests.where((request) => request.path == '/api/v2/lines/${metro1.id}'), hasLength(1));
    await closeApp(tester);
  });

  testWidgets('elsewhere the app keeps its name', (tester) async {
    final names = windowNames(tester);
    await pumpApp(tester, standardBackend());
    GoRouter.of(tester.element(find.byType(Scaffold).first)).push(Routes.stop(chatelet.id));
    await settle(tester);
    expect(names.toSet(), {currentL10n.appTitle});
    await closeApp(tester);
  });

  testWidgets("the installed web app's shortcuts open pages of the app", (tester) async {
    final manifest = jsonDecode(File('web/manifest.json').readAsStringSync()) as Map<String, dynamic>;
    final pages = [for (final shortcut in manifest['shortcuts'] as List) '/${(shortcut as Map)['url']}'];
    expect(pages, [Routes.search, Routes.favorites, Routes.traffic]);
    await pumpApp(tester, standardBackend());
    final router = GoRouter.of(tester.element(find.byType(Scaffold).first));
    for (final page in pages) {
      router.go(page);
      await settle(tester);
      expect(router.state.uri.path, page);
    }
    await closeApp(tester);
  });
}
