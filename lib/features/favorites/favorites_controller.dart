import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:latlong2/latlong.dart';

import '../../core/api/api_exception.dart';
import '../../core/api/api_providers.dart';
import '../../core/api/models.dart';
import '../../core/storage/local_store.dart';
import '../../core/telemetry/telemetry.dart';
import '../../core/utils/geo.dart';
import '../auth/auth_controller.dart';
import '../journey/journey_request.dart';

/// Favorites. With an account they are the server's: the copy kept on the device is shown at once, then replaced by
/// the server's. A guest's stay on the device only, with negative ids, and join the account at sign-in.
class FavoritesController extends AsyncNotifier<List<Favorite>> {
  static const _cacheKey = 'favorites';

  @override
  Future<List<Favorite>> build() async {
    final status = ref.watch(authControllerProvider);
    if (status == AuthStatus.unknown) {
      return const [];
    }

    final cached = await _readCache();
    if (status == AuthStatus.guest) {
      return cached;
    }
    if (cached.isEmpty) {
      return await _fetch() ?? const [];
    }
    if (cached.any(_isLocal)) {
      return _join(cached);
    }
    unawaited(_refresh());
    return cached;
  }

  /// The favorites while those of a guest join the account ([_join]), before [state] has them; null otherwise
  List<Favorite>? _joining;

  /// What was saved as a guest, among [cached], joins the account, each one replaced here by the server's as soon as it
  /// has it, so that none is sent twice. Offline or refused for now (too many requests), what is left waits on the
  /// device for the next start.
  Future<List<Favorite>> _join(List<Favorite> cached) async {
    final session = _session;
    final api = ref.read(mobilityApiProvider);
    _joining = cached;
    try {
      // The server keeps a place sent twice twice: one it has already (its answer was lost) isn't sent again
      final places = cached.any((favorite) => _isLocal(favorite) && favorite.kind == FavoriteKind.place)
          ? (await api.favorites()).where((favorite) => favorite.kind == FavoriteKind.place).toList()
          : const <Favorite>[];
      for (var local = _firstLocal; local != null && _session == session; local = _firstLocal) {
        final favorite = local;
        var saved = places.where((place) => _samePlace(place, favorite)).firstOrNull;
        try {
          saved ??= await api.addFavorite(_body(favorite));
        } on ApiException catch (e) {
          // Refused for good (e.g. a line that no longer exists): dropped
          if (e.statusCode != 400 && !e.isNotFound) {
            rethrow;
          }
        }
        if (_session == session) {
          _joining = [for (final existing in _current) if (existing.id != favorite.id) existing else ?saved];
          await _cache(_current);
        }
      }
      return (_session == session ? await _fetch() : null) ?? const [];
    } on ApiException catch (_) {
      return _current;
    } finally {
      _joining = null;
    }
  }

  Favorite? get _firstLocal => _current.where(_isLocal).firstOrNull;

  /// [place], saved in the account, is the place [favorite] saved as a guest
  static bool _samePlace(Favorite place, Favorite favorite) =>
      favorite.kind == FavoriteKind.place &&
      place.label == favorite.label?.trim() &&
      metersBetween(LatLng(place.lat ?? 0, place.lon ?? 0), LatLng(favorite.lat ?? 0, favorite.lon ?? 0)) < placeRadius;

  Future<List<Favorite>> _readCache() async {
    final json = await ref.read(localStoreProvider).readJson(_cacheKey);
    return json is List ? json.map((item) => Favorite.fromJson(item as Map<String, dynamic>)).toList() : const [];
  }

  /// The session what is asked belongs to: its answer is ignored once signed out, or the account's favorites would come
  /// back on the device
  int get _session => ref.read(tokenStoreProvider).session;

  /// Counts the changes made here (a star given or taken back, a place moved)
  int _changes = 0;

  /// The favorites once changed here: shown and kept on the device
  Future<void> _change(List<Favorite> favorites) {
    _changes++;
    if (_joining != null) {
      _joining = favorites;
    }
    state = AsyncData(favorites);
    return _cache(favorites);
  }

  /// The server's favorites, kept on the device; null once signed out. An answer asked before a change made here may
  /// not have it: it is ignored, and they are asked once more, else what is here stays.
  Future<List<Favorite>?> _fetch() async {
    final session = _session;
    for (var asked = 0; asked < 2; asked++) {
      final changes = _changes;
      final favorites = await ref.read(mobilityApiProvider).favorites();
      if (_session != session) {
        return null;
      }
      if (_changes == changes) {
        unawaited(_cache(favorites));
        return favorites;
      }
    }
    return _current;
  }

  Future<void> _refresh() async {
    try {
      final favorites = await _fetch();
      if (favorites != null) {
        state = AsyncData(favorites);
      }
    } catch (_) {
      // Offline: keep the cached favorites
    }
  }

  Future<void> _cache(List<Favorite> favorites) =>
      ref.read(localStoreProvider).writeJson(_cacheKey, favorites.map((favorite) => favorite.toJson()).toList());

  List<Favorite> get _current => _joining ?? state.value ?? const [];

  bool get _guest => ref.read(authControllerProvider) != AuthStatus.signedIn;

  static bool _isLocal(Favorite favorite) => favorite.id < 0;

  /// Account: the server stores it. Guest: on the device, as the server would (home and work replace the previous one,
  /// a stop or line saved twice stays once).
  Future<void> _save(Favorite favorite) async {
    final session = _session;
    final Favorite saved;
    if (_guest) {
      final lowestId = _current.fold(0, (lowest, existing) => existing.id < lowest ? existing.id : lowest);
      saved = favorite.copyWith(id: lowestId - 1);
    } else {
      saved = await ref.read(mobilityApiProvider).addFavorite(_body(favorite));
    }
    if (_session != session) {
      return;
    }
    final replaced = saved.kind == FavoriteKind.home || saved.kind == FavoriteKind.work;
    final next = [
      ..._current.where((existing) => existing.id != saved.id && !(replaced && existing.kind == saved.kind)),
      saved,
    ];
    await _change(next);
  }

  /// What the server needs to save [favorite]
  static Map<String, dynamic> _body(Favorite favorite) => switch (favorite.kind) {
        FavoriteKind.stop => {'kind': favorite.kind.apiName, 'stopAreaId': favorite.stopAreaId},
        FavoriteKind.line => {'kind': favorite.kind.apiName, 'lineId': favorite.line?.id},
        _ => {
            'kind': favorite.kind.apiName,
            'label': favorite.label,
            'lat': favorite.lat,
            'lon': favorite.lon,
            'stopAreaId': ?favorite.stopAreaId,
          },
      };

  Future<void> remove(Favorite favorite) async {
    final session = _session;
    if (!_isLocal(favorite)) {
      await ref.read(mobilityApiProvider).deleteFavorite(favorite.id);
    }
    if (_session != session) {
      return;
    }
    final next = _current.where((existing) => existing.id != favorite.id).toList();
    await _change(next);
  }

  /// Takes out [favorite], whose stop or line no longer exists: here at once, in the account only once [undone] says
  /// that "Annuler" wasn't touched, since the server would refuse to save it again
  Future<void> removeGone(Favorite favorite, Future<bool> undone) async {
    final at = _current.indexWhere((existing) => existing.id == favorite.id);
    Future<void> show(List<Favorite> favorites) {
      state = AsyncData(favorites);
      return _cache(favorites);
    }

    List<Favorite> others() => _current.where((existing) => existing.id != favorite.id).toList();
    Future<void> putBack() {
      final favorites = others();
      return show(favorites..insert(at.clamp(0, favorites.length), favorite));
    }

    await show(others());
    final back = await undone;
    if (!_isLocal(favorite) && _guest) {
      // Signed out meanwhile: nothing of the account comes back here
      return;
    }
    if (back) {
      return putBack();
    }
    try {
      await remove(favorite);
    } on ApiException catch (e) {
      if (!e.isNotFound) {
        await putBack();
        rethrow;
      }
    }
  }

  /// Puts back a favorite just removed (the server gives it a new id)
  Future<void> restore(Favorite favorite) => _save(favorite);

  /// Home, work or another saved place
  Future<void> savePlace(FavoriteKind kind, JourneyPlace place) {
    assert(kind == FavoriteKind.home || kind == FavoriteKind.work || kind == FavoriteKind.place);
    Telemetry.current?.feature('favorite');
    return _save(Favorite(id: 0, kind: kind, label: place.name, lat: place.lat, lon: place.lon, stopAreaId: place.stopAreaId));
  }

  /// Renames the saved place [favorite] ([label]) or moves it ([place]: its position and stop area, its name kept unless
  /// it is home or work, named after their address), in its place among the favorites (`PUT`, the same id)
  Future<void> updatePlace(Favorite favorite, {String? label, JourneyPlace? place}) async {
    assert(favorite.kind != FavoriteKind.stop && favorite.kind != FavoriteKind.line);
    final named = favorite.kind == FavoriteKind.place ? favorite.label : place?.name;
    final changed = favorite.copyWith(
      label: label?.trim() ?? named ?? favorite.label,
      lat: place?.lat ?? favorite.lat,
      lon: place?.lon ?? favorite.lon,
      stopAreaId: place == null ? favorite.stopAreaId : place.stopAreaId,
    );
    final session = _session;
    final saved = _isLocal(favorite) ? changed : await ref.read(mobilityApiProvider).updateFavorite(favorite.id, _body(changed));
    if (_session != session) {
      return;
    }
    final next = [for (final existing in _current) existing.id == favorite.id ? saved : existing];
    await _change(next);
  }

  /// A saved place (home, work or another place) within [placeRadius] of [lat], [lon]; null without
  Favorite? placeFavorite(double lat, double lon) => _current
      .where((favorite) =>
          favorite.kind != FavoriteKind.stop &&
          favorite.kind != FavoriteKind.line &&
          favorite.lat != null &&
          favorite.lon != null &&
          metersBetween(LatLng(favorite.lat!, favorite.lon!), LatLng(lat, lon)) < placeRadius)
      .firstOrNull;

  Future<void> toggleStop(StopAreaSummary stop) async {
    final existing = stopFavorite(stop.id);
    if (existing == null) {
      Telemetry.current?.feature('favorite');
    }
    existing != null
        ? await remove(existing)
        : await _save(Favorite(
            id: 0, kind: FavoriteKind.stop, label: stop.name, lat: stop.lat, lon: stop.lon, stopAreaId: stop.id, stop: stop));
  }

  Future<void> toggleLine(LineSummary line) async {
    final existing = lineFavorite(line.id);
    if (existing == null) {
      Telemetry.current?.feature('favorite');
    }
    existing != null ? await remove(existing) : await _save(Favorite(id: 0, kind: FavoriteKind.line, line: line));
  }

  Favorite? stopFavorite(String stopAreaId) =>
      _current.where((favorite) => favorite.kind == FavoriteKind.stop && favorite.stopAreaId == stopAreaId).firstOrNull;

  Favorite? lineFavorite(String lineId) =>
      _current.where((favorite) => favorite.kind == FavoriteKind.line && favorite.line?.id == lineId).firstOrNull;
}

/// Two places closer than this are the same one
const placeRadius = 30.0;

final favoritesProvider = AsyncNotifierProvider<FavoritesController, List<Favorite>>(FavoritesController.new);

/// Journey place of a saved place (home, work, place)
JourneyPlace favoritePlace(Favorite favorite) => favorite.stopAreaId != null && favorite.kind != FavoriteKind.stop
    ? JourneyPlace.stopArea(name: favorite.label ?? '', id: favorite.stopAreaId!, lat: favorite.lat, lon: favorite.lon)
    : JourneyPlace.point(name: favorite.label ?? '', lat: favorite.lat ?? 0, lon: favorite.lon ?? 0);
