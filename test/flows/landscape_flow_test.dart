import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:website_app/app/router.dart';
import 'package:website_app/app/routes.dart';
import 'package:website_app/features/favorites/favorite_star.dart';
import 'package:website_app/l10n/l10n.dart';

import '../support/samples.dart';
import '../support/standard_backend.dart';
import '../support/test_app.dart';

/// A phone held sideways: 360 dp high
void main() {
  const small = Size(780, 360);

  testWidgets('the page beside the map, not a sheet over the strip left of it', (tester) async {
    await pumpApp(tester, standardBackend(), size: small);

    expect(find.byType(DraggableScrollableSheet), findsNothing);
    // Half of the screen each
    expect(tester.getRect(find.text(currentL10n.homeSearchHint)).right, lessThan(small.width / 2));

    await closeApp(tester);
  });

  testWidgets('a tablet upright keeps the sheet', (tester) async {
    await pumpApp(tester, standardBackend(), size: const Size(700, 1000));
    expect(find.byType(DraggableScrollableSheet), findsOneWidget);
    await closeApp(tester);
  });

  testWidgets('"Quand partir ?" fits: the time chosen can be applied', (tester) async {
    final backend = standardBackend();
    await pumpApp(tester, backend, size: small);
    ProviderScope.containerOf(tester.element(find.byType(MaterialApp))).read(routerProvider).push(Routes.stop(chatelet.id));
    await settle(tester);
    await tapOn(tester, find.text(currentL10n.goThere));

    await tapOn(tester, find.text(currentL10n.timeNow).first);
    await tapOn(tester, find.text(currentL10n.timeArriveBy));

    expect(tester.takeException(), isNull);
    expect(tester.getRect(find.text(currentL10n.apply)).bottom, lessThanOrEqualTo(small.height));
    await tapOn(tester, find.text(currentL10n.apply));
    expect(backend.requestsTo('/api/v2/journeys').last.queryParameters['datetime'], isNotNull);

    await closeApp(tester);
  });

  testWidgets("a favorite's menu fits, whatever its lines", (tester) async {
    await pumpApp(tester, standardBackend(), size: small);
    final context = tester.element(find.text(currentL10n.homeSearchHint));
    late WidgetRef ref;
    showDialog<void>(context: context, builder: (_) => Consumer(builder: (_, own, _) {
      ref = own;
      return const SizedBox.shrink();
    }));
    await settle(tester);
    showFavoriteMenu(context, ref, StopTarget(chatelet), more: [
      for (var i = 0; i < 6; i++) (icon: Icons.tune, label: 'Action $i', onTap: () {}),
    ]);
    await settle(tester);

    expect(tester.takeException(), isNull);
    await tester.scrollUntilVisible(find.text('Action 5'), 60, scrollable: find.byType(Scrollable).last);
    expect(tester.getRect(find.text('Action 5')).bottom, lessThanOrEqualTo(small.height));

    await closeApp(tester);
  });
}
