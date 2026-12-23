import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:website_app/app/app.dart';
import 'package:website_app/app/router.dart';
import 'package:website_app/app/routes.dart';
import 'package:website_app/core/widgets/sideways.dart';
import 'package:website_app/features/search/search_screen.dart';
import 'package:website_app/features/stops/stop_screen.dart';
import 'package:website_app/l10n/l10n.dart';

import '../support/standard_backend.dart';
import '../support/test_app.dart';

/// The app with a keyboard and a mouse (web, desktop)
void main() {
  final search = find.byType(SearchScreen, skipOffstage: false);

  testWidgets('"/" opens the search, whatever the key that types it, and is typed in the search once there', (tester) async {
    await pumpApp(tester, standardBackend());
    // A French keyboard: Shift and the key of ":"
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.semicolon, character: '/');
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await settle(tester);
    expect(search, findsOneWidget);

    // Left to the text field ("12/14 rue de Rivoli"), no second search over this one
    expect(await tester.sendKeyEvent(LogicalKeyboardKey.slash, character: '/'), isFalse);
    await settle(tester);
    expect(search, findsOneWidget);

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await settle(tester);
    expect(search, findsNothing);
    await closeApp(tester);
  });

  testWidgets('Esc on a page opened by a link, nothing under it, shows the home page', (tester) async {
    await pumpApp(tester, standardBackend());
    ProviderScope.containerOf(tester.element(find.byType(MobilityApp))).read(routerProvider).go(Routes.traffic);
    await settle(tester);
    expect(find.text(currentL10n.homeSearchHint), findsNothing);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await settle(tester);
    expect(find.text(currentL10n.homeSearchHint), findsOneWidget);
    // Nothing further back
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await settle(tester);
    expect(find.text(currentL10n.homeSearchHint), findsOneWidget);
    await closeApp(tester);
  });

  testWidgets('Enter in the search opens its first result on a computer, only puts the keyboard away on a phone', (tester) async {
    await pumpApp(tester, standardBackend());
    await tapOn(tester, find.text(currentL10n.homeSearchHint));
    // At once: the search hasn't even started
    await tester.enterText(find.byType(TextField), 'chatelet');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await settle(tester);

    final computer = defaultTargetPlatform == TargetPlatform.linux;
    expect(find.byType(StopScreen), computer ? findsOneWidget : findsNothing);
    if (!computer) {
      expect(find.text('Châtelet (Paris)'), findsOneWidget);
    }
    await closeApp(tester);
  }, variant: const TargetPlatformVariant({TargetPlatform.linux, TargetPlatform.android}));

  testWidgets('a row wider than the page is dragged sideways with the mouse', (tester) async {
    await pumpApp(tester, standardBackend(), size: const Size(320, 800));
    final favorites = find.text(currentL10n.favoritesShort);
    final before = tester.getTopLeft(favorites).dx;
    final row = find.ancestor(of: find.text(currentL10n.home), matching: find.byType(SidewaysScroll));
    await tester.drag(row, const Offset(-300, 0), kind: PointerDeviceKind.mouse);
    await settle(tester);
    expect(tester.getTopLeft(favorites).dx, lessThan(before));
    await closeApp(tester);
  });
}
