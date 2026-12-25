import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:website_app/core/widgets/ui.dart';
import 'package:website_app/features/daily_trips/daily_trip_widgets.dart';
import 'package:website_app/features/daily_trips/daily_trips.dart';
import 'package:website_app/features/journey/journey_request.dart';
import 'package:website_app/features/journey/journey_screen.dart';
import 'package:website_app/l10n/l10n.dart';

import '../support/memory_store.dart';
import '../support/samples.dart';
import '../support/standard_backend.dart';
import '../support/test_app.dart';

/// "Retiré de vos trajets · Annuler": offered for a few seconds on the page it was shown on, never following the user
/// across pages for minutes, over GO's button, in a language the app no longer speaks
void main() {
  final saved = DateTime.utc(2026, 10, 7, 7);
  final trip = DailyTrip.of(
    journey([walk(saved, 300), transit(saved.add(const Duration(minutes: 5)), 480)]),
    const JourneyRequest(
      from: JourneyPlace.point(name: '10 Rue de Rivoli', lat: 48.86, lon: 2.34),
      to: JourneyPlace.point(name: 'Bureau', lat: 48.8484, lon: 2.3959),
    ),
    now: saved,
  );

  /// The message saying a favorite was removed, in either language
  Finder removedMessage() => find.textContaining(RegExp('retiré de vos favoris|removed from your favorites'));

  /// The home page with [trip], removed from its menu: the message offering to put it back
  Future<MemoryStore> removeTrip(WidgetTester tester) async {
    final store = await pumpApp(
      tester,
      standardBackend(),
      store: MemoryStore({DailyTrips.key: [trip.toJson()]}),
      position: LatLng(nation.lat, nation.lon),
    );
    await scrollTo(tester, find.byType(DailyTripCard));
    await tapOn(tester, find.byTooltip(currentL10n.dailyTripMenu));
    await tapOn(tester, find.text(currentL10n.favoriteRemove));
    expect(removedMessage(), findsOneWidget);
    expect(find.text(currentL10n.undo), findsOneWidget);
    return store;
  }

  testWidgets('a trip removed on a slow device is offered back too, its card gone meanwhile', (tester) async {
    final store = _SlowStore({DailyTrips.key: [trip.toJson()]});
    await pumpApp(tester, standardBackend(), store: store, position: LatLng(nation.lat, nation.lon));
    await scrollTo(tester, find.byType(DailyTripCard));
    await tapOn(tester, find.byTooltip(currentL10n.dailyTripMenu));
    await tester.tap(find.text(currentL10n.favoriteRemove));
    await settle(tester, const Duration(seconds: 1));
    expect(find.byType(DailyTripCard), findsNothing);
    store.written!.complete();
    await settle(tester);

    expect(tester.takeException(), isNull);
    expect(removedMessage(), findsOneWidget);
    await tapOn(tester, find.text(currentL10n.undo));
    expect(find.byType(DailyTripCard), findsOneWidget);
    await closeApp(tester);
  });

  testWidgets('the message offering to undo a deletion goes after a few seconds', (tester) async {
    final store = await removeTrip(tester);

    // Still there to change one's mind
    await settle(tester, undoSnackBarDuration - const Duration(seconds: 3));
    expect(find.text(currentL10n.undo), findsOneWidget);
    // Then gone by itself, and the trip with it
    await settle(tester, const Duration(seconds: 4));
    expect(removedMessage(), findsNothing);
    expect(find.text(currentL10n.undo), findsNothing);
    expect(store.values[DailyTrips.key], '[]');

    await closeApp(tester);
  });

  testWidgets('the message offering to undo a deletion goes with its page', (tester) async {
    await removeTrip(tester);

    // Another page: the journey search ("Ajouter un trajet", the list now empty)
    await tapOn(tester, find.text(currentL10n.dailyTripAdd));
    expect(find.byType(JourneyScreen), findsOneWidget);
    expect(removedMessage(), findsNothing);
    expect(find.text(currentL10n.undo), findsNothing);

    await closeApp(tester);
  });

  testWidgets('the message offering to undo a deletion goes when the language changes', (tester) async {
    await removeTrip(tester);

    final container = ProviderScope.containerOf(tester.element(find.byType(MaterialApp)));
    await container.read(localeProvider.notifier).select(const Locale('en'));
    await settle(tester);
    expect(removedMessage(), findsNothing);
    expect(find.text(currentL10n.undo), findsNothing);

    await closeApp(tester);
  });
}

/// A device whose first writing of the trips waits
class _SlowStore extends MemoryStore {
  _SlowStore(super.initial);

  Completer<void>? written;

  @override
  Future<void> writeJson(String key, Object? value) async {
    // Not the values given at the start
    if (key == DailyTrips.key && values.containsKey(key) && written == null) {
      written = Completer<void>();
      await written!.future;
    }
    return super.writeJson(key, value);
  }
}
