import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:website_app/core/api/models.dart';
import 'package:website_app/features/auth/auth_controller.dart';
import 'package:website_app/features/favorites/favorites_controller.dart';

import '../../support/fake_backend.dart';
import '../../support/memory_store.dart';
import '../../support/test_container.dart';

/// Taking out a favorite whose stop or line no longer exists (`FavoritesController.removeGone`)
void main() {
  const saved = [
    {'id': 6, 'kind': 'PLACE', 'label': 'Piscine', 'lat': 48.8, 'lon': 2.3},
    {'id': 7, 'kind': 'STOP', 'label': 'Ancien arrêt', 'stopAreaId': 'IDFM:999'},
    {'id': 8, 'kind': 'LINE'},
  ];

  test('put back where it was, nothing asked of the server', () async {
    final backend = FakeBackend()..get('/api/v2/me/favorites', saved);
    final container = testContainer(backend, refreshToken: 'refresh');
    await sessionOf(container);
    final favorites = await container.read(favoritesProvider.future);
    List<int> ids() => [for (final favorite in container.read(favoritesProvider).value!) favorite.id];

    final undone = Completer<bool>();
    final done = container.read(favoritesProvider.notifier).removeGone(favorites[1], undone.future);
    expect(ids(), [6, 8]);
    undone.complete(true);
    await done;

    expect(ids(), [6, 7, 8]);
    expect(backend.requests.where((request) => request.method == 'DELETE'), isEmpty);
  });

  test('nothing of the account comes back once signed out', () async {
    final backend = FakeBackend()
      ..get('/api/v2/me/favorites', saved)
      ..post('/api/logout', null);
    final store = MemoryStore();
    final container = testContainer(backend, store: store, refreshToken: 'refresh');
    await sessionOf(container);
    final Favorite gone = (await container.read(favoritesProvider.future))[1];

    final undone = Completer<bool>();
    final done = container.read(favoritesProvider.notifier).removeGone(gone, undone.future);
    await container.read(authControllerProvider.notifier).signOut();
    undone.complete(true);
    await done;

    expect(await container.read(favoritesProvider.future), isEmpty);
    expect(await store.readJson('favorites'), isNull);
  });
}
