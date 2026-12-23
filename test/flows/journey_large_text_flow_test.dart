import 'dart:async';

import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:website_app/app/router.dart';
import 'package:website_app/app/routes.dart';
import 'package:website_app/features/journey/journey_detail_screen.dart';
import 'package:website_app/features/journey/widgets/journey_card.dart';
import 'package:website_app/l10n/l10n.dart';

import '../support/android_text_scaler.dart';
import '../support/samples.dart';
import '../support/standard_backend.dart';
import '../support/test_app.dart';

void main() {
  testWidgets("a large text on a small phone: a journey's arrival on one line, under its duration", (tester) async {
    await pumpApp(tester, standardBackend(), size: const Size(320, 640), textScaler: const AndroidTextScaler());
    final router = ProviderScope.containerOf(tester.element(find.byType(MaterialApp))).read(routerProvider);
    unawaited(router.push(Uri(path: Routes.journeyPath, queryParameters: {'from': 'here', 'to': gareDeLyon.id}).toString()));
    await settle(tester);
    await tapOn(tester, find.byType(JourneyCard).first);
    final arrival = find.descendant(
      of: find.byType(JourneyDetailScreen),
      matching: find.textContaining(RegExp('^${RegExp.escape(currentL10n.arrivalAt(''))}\\d\\d:\\d\\d\$')),
    );
    expect(arrival, findsOneWidget);
    final paragraph = tester.renderObject<RenderParagraph>(find.descendant(of: arrival, matching: find.byType(RichText)));
    expect(paragraph.getBoxesForSelection(const TextSelection(baseOffset: 0, extentOffset: 13)).map((box) => box.top).toSet(), hasLength(1));
    await closeApp(tester);
  });
}
