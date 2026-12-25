import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:website_app/app/router.dart';
import 'package:website_app/app/routes.dart';
import 'package:website_app/features/journey/journey_request.dart';
import 'package:website_app/l10n/l10n.dart';

import '../support/fake_backend.dart';
import '../support/samples.dart';
import '../support/standard_backend.dart';
import '../support/test_app.dart';

/// A journey received as a link, whose search can't be done
void main() {
  String link() => Routes.journeyDetailOf(
        JourneyRequest(
          from: JourneyPlace.stopArea(name: chatelet.name, id: chatelet.id),
          to: JourneyPlace.stopArea(name: nation.name, id: nation.id),
        ),
        journey([transit(DateTime.now().add(const Duration(minutes: 5)), 600)]),
      );

  Future<void> open(WidgetTester tester) async {
    ProviderScope.containerOf(tester.element(find.byType(MaterialApp))).read(routerProvider).go(link());
    await settle(tester);
  }

  testWidgets("a guest's searches of the day used: said, with signing in, not a journey not found", (tester) async {
    final backend = standardBackend()
      ..on('GET', '/api/v2/journeys', (_) => FakeResponse.problem(429, code: 'guest_journey_limit'));
    await pumpApp(tester, backend);
    await open(tester);
    expect(find.text(currentL10n.errorGuestJourneyLimit), findsOne);
    expect(find.text(currentL10n.signInAction), findsOne);
    expect(find.text(currentL10n.journeyNotFound), findsNothing);
    expect(backend.requestsTo('/api/v2/journeys'), hasLength(1));
    await closeApp(tester);
  });

  testWidgets('without network: said at once, tried again on a tap only', (tester) async {
    final backend = standardBackend();
    await pumpApp(tester, backend);
    backend.down = true;
    await open(tester);
    expect(find.text(currentL10n.errorServerUnreachable), findsOne);
    final asked = backend.requestsTo('/api/v2/journeys').length;
    expect(asked, 1);

    backend.down = false;
    await tapOn(tester, find.text(currentL10n.retry));
    expect(backend.requestsTo('/api/v2/journeys'), hasLength(asked + 1));
    expect(find.text(currentL10n.errorServerUnreachable), findsNothing);
    await closeApp(tester);
  });
}
