import 'package:flutter_test/flutter_test.dart';
import 'package:website_app/core/widgets/ui.dart';
import 'package:website_app/features/favorites/favorites_screen.dart';
import 'package:website_app/features/home/home_block_widgets.dart';
import 'package:website_app/l10n/l10n.dart';

import '../support/fake_backend.dart';
import '../support/memory_store.dart';
import '../support/samples.dart';
import '../support/standard_backend.dart';
import '../support/test_app.dart';

/// A stop or a line saved that IDFM's data no longer has (its id changed, the line closed)
void main() {
  // As the server gives them: no stop nor line behind their ids
  const goneStop = {'id': 7, 'kind': 'STOP', 'label': 'Ancien arrêt', 'lat': 48.85, 'lon': 2.35, 'stopAreaId': 'IDFM:999'};
  const goneLine = {'id': 8, 'kind': 'LINE'};
  const departures = '/api/v2/stops/IDFM:999/departures';

  /// An account's app on [saved], the server refusing to save them again
  Future<({FakeBackend backend, MemoryStore store})> pumpGone(WidgetTester tester, List<Map<String, Object?>> saved) async {
    final backend = standardBackend()
      ..get('/api/v2/me/favorites', saved)
      ..on('GET', departures, (_) => FakeResponse.problem(404, detail: 'Unknown stop'))
      ..on('DELETE', '/api/v2/me/favorites/*', (_) => const FakeResponse(null, status: 204))
      ..on('POST', '/api/v2/me/favorites', (_) => FakeResponse.problem(400, detail: 'Unknown stop'));
    final store = MemoryStore({'favorites': saved});
    await pumpApp(tester, backend, store: store, refreshToken: 'refresh');
    return (backend: backend, store: store);
  }

  List<String> deleted(FakeBackend backend) =>
      [for (final request in backend.requests) if (request.method == 'DELETE') request.path];

  Finder listed(String text) => find.descendant(of: find.byType(FavoritesScreen), matching: find.text(text));

  testWidgets('a stop and a line that no longer exist are said so in "Mes favoris", and taken out', (tester) async {
    final (:backend, :store) = await pumpGone(tester, [goneStop, goneLine]);
    await scrollTo(tester, find.text(currentL10n.favoritesShort));
    await tapOn(tester, find.text(currentL10n.favoritesShort));
    expect(listed('Ancien arrêt'), findsOneWidget);
    expect(listed(currentL10n.favoriteGoneLine), findsOneWidget);
    expect(listed(currentL10n.favoriteGone), findsNWidgets(2));

    await tapOn(tester, find.byTooltip(currentL10n.favoriteOptions('Ancien arrêt')));
    await tapOn(tester, find.text(currentL10n.favoriteRemove));
    expect(listed('Ancien arrêt'), findsNothing);
    // The server would refuse to save it again: nothing is asked while "Annuler" is offered
    expect(deleted(backend), isEmpty);
    await tapOn(tester, find.text(currentL10n.undo));
    expect(listed('Ancien arrêt'), findsOneWidget);
    await settle(tester, undoSnackBarDuration + const Duration(seconds: 2));
    expect(deleted(backend), isEmpty);
    expect(store.values['favorites'], contains('IDFM:999'));

    // Its page would only say "Introuvable": a tap opens its menu
    await tapOn(tester, listed(currentL10n.favoriteGoneLine));
    await tapOn(tester, find.text(currentL10n.favoriteRemove));
    await settle(tester, undoSnackBarDuration + const Duration(seconds: 2));
    expect(deleted(backend), ['/api/v2/me/favorites/8']);
    expect(listed(currentL10n.favoriteGoneLine), findsNothing);
    expect(listed('Ancien arrêt'), findsOneWidget);

    await closeApp(tester);
  });

  testWidgets('one that could not be taken out of the account comes back, said', (tester) async {
    final (:backend, store: _) = await pumpGone(tester, [goneStop, goneLine]);
    backend.on('DELETE', '/api/v2/me/favorites/*', (_) => FakeResponse.problem(500, detail: 'Panne'));
    await scrollTo(tester, find.text(currentL10n.favoritesShort));
    await tapOn(tester, find.text(currentL10n.favoritesShort));

    await tapOn(tester, listed('Ancien arrêt'));
    await tapOn(tester, find.text(currentL10n.favoriteRemove));
    expect(listed('Ancien arrêt'), findsNothing);
    await settle(tester, undoSnackBarDuration + const Duration(seconds: 1));
    expect(listed('Ancien arrêt'), findsOneWidget);
    expect(find.textContaining(currentL10n.errorServer), findsOneWidget);

    await closeApp(tester);
  });

  testWidgets("the home page's block of a stop that no longer exists says so and has the menu", (tester) async {
    final (:backend, store: _) = await pumpGone(tester, [goneStop]);
    final block = find.byType(StopBlocksView);
    await scrollTo(tester, block);
    expect(find.descendant(of: block, matching: find.text(currentL10n.favoriteGone)), findsOneWidget);

    await tester.longPress(find.descendant(of: block, matching: find.text('Ancien arrêt')));
    await settle(tester);
    expect(find.text(currentL10n.blockRemove), findsOneWidget);
    await tapOn(tester, find.text(currentL10n.favoriteRemove));
    expect(block, findsNothing);
    await settle(tester, undoSnackBarDuration + const Duration(seconds: 2));
    expect(deleted(backend), ['/api/v2/me/favorites/7']);

    await closeApp(tester);
  });

  testWidgets('a stop that could not be read is not said gone', (tester) async {
    final backend = standardBackend()
      ..on('GET', '/api/v2/stops/${chatelet.id}/departures', (_) => FakeResponse.problem(500, detail: 'Panne'));
    final store = MemoryStore({
      'favorites': [
        {'id': -1, 'kind': 'STOP', 'label': 'Châtelet', 'lat': chatelet.lat, 'lon': chatelet.lon, 'stopAreaId': chatelet.id, 'stop': chatelet.toJson()},
      ],
    });
    await pumpApp(tester, backend, store: store);
    final block = find.byType(StopBlocksView);
    await scrollTo(tester, block);
    expect(find.text(currentL10n.favoriteGone), findsNothing);
    expect(find.descendant(of: block, matching: find.textContaining(currentL10n.errorServer)), findsOneWidget);

    await closeApp(tester);
  });
}
