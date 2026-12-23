import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/routes.dart';
import '../../app/theme.dart';
import '../../core/api/models.dart';
import '../../core/widgets/ui.dart';
import '../../l10n/l10n.dart';
import '../daily_trips/daily_trip_widgets.dart';
import '../daily_trips/daily_trips.dart';
import '../home/home_blocks.dart';
import '../journey/journey_request.dart';
import 'favorites_controller.dart';

/// What the star saves (Q4: one gesture for every kind): a stop, a line, a place or a trip. Each is found again in
/// "Mes favoris", and feeds the home page's blocks.
sealed class FavoriteTarget {
  const FavoriteTarget();
}

class StopTarget extends FavoriteTarget {
  const StopTarget(this.stop);

  final StopAreaSummary stop;
}

class LineTarget extends FavoriteTarget {
  const LineTarget(this.line);

  final LineSummary line;
}

/// A place: an address, a shop, a point of the map, a Vélib station
class PlaceTarget extends FavoriteTarget {
  const PlaceTarget(this.place);

  final JourneyPlace place;
}

/// A place saved already (home, work or another place), found by its id: its pill, its row of "Mes favoris"
class SavedPlaceTarget extends FavoriteTarget {
  const SavedPlaceTarget(this.favorite);

  final Favorite favorite;
}

/// A stop or a line saved whose stop or line no longer exists in IDFM's data, found by its id: it can only be taken out
class GoneTarget extends FavoriteTarget {
  const GoneTarget(this.favorite);

  final Favorite favorite;
}

/// A journey option, saved as a daily trip
class TripTarget extends FavoriteTarget {
  const TripTarget(this.journey, this.request);

  final JourneyOption journey;
  final JourneyRequest? request;
}

/// Whether [target] is among the favorites (watched: the caller is rebuilt when it changes)
bool watchSaved(WidgetRef ref, FavoriteTarget target) {
  ref.watch(favoritesProvider);
  if (target is TripTarget) {
    ref.watch(dailyTripsProvider);
  }
  return _saved(ref, target) != null;
}

/// The favorite or trip [target] is saved as, null when it isn't
Object? _saved(WidgetRef ref, FavoriteTarget target) {
  final favorites = ref.read(favoritesProvider.notifier);
  return switch (target) {
    StopTarget(:final stop) => favorites.stopFavorite(stop.id),
    LineTarget(:final line) => favorites.lineFavorite(line.id),
    PlaceTarget(:final place) => place.lat == null ? null : favorites.placeFavorite(place.lat!, place.lon!),
    SavedPlaceTarget(:final favorite) || GoneTarget(:final favorite) =>
      (ref.read(favoritesProvider).value ?? const <Favorite>[]).where((other) => other.id == favorite.id).firstOrNull,
    TripTarget(:final journey) => ref.read(dailyTripsProvider.notifier).find(journey),
  };
}

/// How [target] is named in the messages: the stop's or the place's name, `Métro 1`, `Maison → Travail`
String favoriteName(WidgetRef ref, FavoriteTarget target) => switch (target) {
      StopTarget(:final stop) => stop.name,
      LineTarget(:final line) => line.label,
      PlaceTarget(:final place) => place.name,
      SavedPlaceTarget(:final favorite) => savedPlaceName(favorite),
      GoneTarget(:final favorite) => favorite.stop?.name ?? favorite.label ?? currentL10n.favoriteGoneLine,
      TripTarget(:final journey, :final request) =>
        _tripName(ref, DailyTrip(id: '', journey: journey, request: request ?? const JourneyRequest())),
    };

/// "Maison", "Travail", or the name given to a place
String savedPlaceName(Favorite favorite) => switch (favorite.kind) {
      FavoriteKind.home => currentL10n.home,
      FavoriteKind.work => currentL10n.work,
      _ => favorite.label ?? '',
    };

/// `Maison → Travail`: as the home page's card names it, after the places searched
String _tripName(WidgetRef ref, DailyTrip trip) {
  final favorites = ref.read(favoritesProvider).value ?? const <Favorite>[];
  return currentL10n.dailyTripName(tripPlaceName(trip.start, favorites), tripPlaceName(trip.end, favorites));
}

/// Saves [target], or takes it out when it is saved already: the same messages for every kind. Saved: "« X » ajouté à
/// vos favoris" (a place with "Renommer", to name it at once); taken out: "« X » retiré de vos favoris" with "Annuler".
Future<void> toggleFavorite(BuildContext context, WidgetRef ref, FavoriteTarget target) async {
  HapticFeedback.lightImpact();
  final messenger = ScaffoldMessenger.of(context);
  // The root navigator, to name a place from its message once the page that saved it may be gone: a context inside
  // it (its overlay's), never its own, which has no navigator above it
  final navigator = Navigator.of(context, rootNavigator: true);
  final name = favoriteName(ref, target);
  final saved = _saved(ref, target);
  final favorites = ref.read(favoritesProvider.notifier);
  final trips = ref.read(dailyTripsProvider.notifier);
  // A star given: what it feeds on the home page comes back if the user had taken it out
  final layout = ref.read(homeLayoutProvider.notifier);
  try {
    switch ((target, saved)) {
      case (TripTarget(), final DailyTrip trip):
        final at = trips.indexOf(trip);
        await trips.remove(trip);
        showUndoSnackBar(messenger, currentL10n.favoriteRemovedNamed(name), () => trips.restore(trip, at < 0 ? 0 : at));
      case (TripTarget(:final journey, :final request), _):
        await trips.save(journey, request ?? const JourneyRequest());
        await layout.starred(const TripsBlock().hideKey);
        _showSaved(messenger, name);
      case (GoneTarget(), final Favorite favorite):
        final undone = Completer<bool>();
        unawaited(showUndoSnackBar(messenger, currentL10n.favoriteRemovedNamed(name), () async => undone.complete(true)).then((_) {
          if (!undone.isCompleted) {
            undone.complete(false);
          }
        }));
        await favorites.removeGone(favorite, undone.future);
      case (GoneTarget(), _):
        break;
      case (_, final Favorite favorite):
        await favorites.remove(favorite);
        showUndoSnackBar(
          messenger,
          currentL10n.favoriteRemovedNamed(name),
          () => _guarded(messenger, () => favorites.restore(favorite)),
        );
      case (StopTarget(:final stop), _):
        await favorites.toggleStop(stop);
        await layout.starred(StopBlock(stopId: stop.id).hideKey);
        _showSaved(messenger, name);
      case (LineTarget(:final line), _):
        await favorites.toggleLine(line);
        await layout.starred(const TrafficBlock().hideKey);
        _showSaved(messenger, name);
      case (SavedPlaceTarget(:final favorite), _):
        await favorites.restore(favorite);
        _showSaved(messenger, name);
      case (PlaceTarget(:final place), _):
        await favorites.savePlace(FavoriteKind.place, place);
        final added = favorites.placeFavorite(place.lat!, place.lon!);
        _showSaved(
          messenger,
          name,
          action: added == null
              ? null
              : SnackBarAction(
                  label: currentL10n.favoriteRename,
                  onPressed: () {
                    final context = navigator.overlay?.context;
                    if (context != null && context.mounted) {
                      _rename(context, favorites, added);
                    }
                  },
                ),
        );
    }
  } catch (e, stackTrace) {
    debugPrint('Favorite action failed: $e\n$stackTrace');
    messenger.showSnackBar(SnackBar(content: Text(currentL10n.favoriteNotSaved('$e'))));
  }
}

Future<void> _guarded(ScaffoldMessengerState messenger, Future<void> Function() action) async {
  try {
    await action();
  } catch (e) {
    messenger.showSnackBar(SnackBar(content: Text(currentL10n.favoriteNotSaved('$e'))));
  }
}

void _showSaved(ScaffoldMessengerState messenger, String name, {SnackBarAction? action}) {
  messenger
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(
      content: Text(currentL10n.favoriteAddedNamed(name)),
      duration: undoSnackBarDuration,
      persist: action != null && WidgetsBinding.instance.platformDispatcher.accessibilityFeatures.accessibleNavigation,
      action: action,
    ));
}

/// Takes [favorite] out of the favorites, "Annuler" putting it back (Mes favoris, the menus)
Future<void> removeSavedFavorite(BuildContext context, WidgetRef ref, Favorite favorite, String name) async {
  final messenger = ScaffoldMessenger.of(context);
  final favorites = ref.read(favoritesProvider.notifier);
  await _guarded(messenger, () async {
    await favorites.remove(favorite);
    showUndoSnackBar(messenger, currentL10n.favoriteRemovedNamed(name), () => _guarded(messenger, () => favorites.restore(favorite)));
  });
}

/// Takes the daily trip [trip] out, "Annuler" putting it back where it was
Future<void> removeSavedTrip(BuildContext context, WidgetRef ref, DailyTrip trip) async {
  final messenger = ScaffoldMessenger.of(context);
  final trips = ref.read(dailyTripsProvider.notifier);
  final at = trips.indexOf(trip);
  // Before: its card, which gives [ref], goes with it
  final name = _tripName(ref, trip);
  await trips.remove(trip);
  showUndoSnackBar(messenger, currentL10n.favoriteRemovedNamed(name), () => trips.restore(trip, at < 0 ? 0 : at));
}

/// The star of a stop, a line, a place or a trip: full and amber once saved, a tap saving it or taking it out
class FavoriteStar extends ConsumerWidget {
  const FavoriteStar({super.key, required this.target});

  final FavoriteTarget target;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final saved = watchSaved(ref, target);
    return IconButton(
      tooltip: saved ? context.l10n.favoriteRemove : context.l10n.favoriteAdd,
      icon: Icon(saved ? Icons.star : Icons.star_border, color: saved ? context.colors.warning : null),
      onPressed: () => toggleFavorite(context, ref, target),
    );
  }
}

/// Names the saved place [favorite] anew (a dialog with its name), in its place among the favorites
Future<void> renamePlace(BuildContext context, WidgetRef ref, Favorite favorite) =>
    _rename(context, ref.read(favoritesProvider.notifier), favorite);

Future<void> _rename(BuildContext context, FavoritesController favorites, Favorite favorite) async {
  final messenger = ScaffoldMessenger.of(context);
  final name = await showDialog<String>(
    context: context,
    useRootNavigator: true,
    builder: (context) => _RenameDialog(initial: favorite.label ?? ''),
  );
  if (name == null || name.trim().isEmpty || name.trim() == favorite.label) {
    return;
  }
  await _guarded(messenger, () => favorites.updatePlace(favorite, label: name));
}

/// Owns its text controller: gone with the dialog, whatever closes it
class _RenameDialog extends StatefulWidget {
  const _RenameDialog({required this.initial});

  final String initial;

  @override
  State<_RenameDialog> createState() => _RenameDialogState();
}

class _RenameDialogState extends State<_RenameDialog> {
  late final _controller = TextEditingController(text: widget.initial)
    ..selection = TextSelection(baseOffset: 0, extentOffset: widget.initial.length);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(context.l10n.favoriteRenameTitle),
      content: TextField(
        controller: _controller,
        autofocus: true,
        maxLength: 200,
        textCapitalization: TextCapitalization.sentences,
        onSubmitted: (value) => value.trim().isEmpty ? null : Navigator.pop(context, value),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: Text(MaterialLocalizations.of(context).cancelButtonLabel)),
        // Off without a name: a place always has one
        ValueListenableBuilder(
          valueListenable: _controller,
          builder: (context, value, _) => TextButton(
            onPressed: value.text.trim().isEmpty ? null : () => Navigator.pop(context, value.text),
            child: Text(context.l10n.favoriteRename),
          ),
        ),
      ],
    );
  }
}

/// Lets the user choose a new address for the saved place [favorite] (home, work or a place, which keeps its name)
Future<void> moveSavedPlace(BuildContext context, WidgetRef ref, Favorite favorite) async {
  final messenger = ScaffoldMessenger.of(context);
  final router = GoRouter.of(context);
  final favorites = ref.read(favoritesProvider.notifier);
  final place = await router.push<JourneyPlace>(Routes.pickPlace(savedPlaceName(favorite), allowCurrentLocation: false));
  if (place == null) {
    return;
  }
  await _guarded(messenger, () => favorites.updatePlace(favorite, place: place));
}

/// One more line of [showFavoriteMenu], after the favorite's own
typedef FavoriteMenuItem = ({IconData icon, String label, VoidCallback onTap});

/// The same menu for a favorite wherever it is long pressed or its "⋮" touched (the departures around, a place's pill,
/// a block of the home page, "Mes favoris"): save it or take it out, and for a saved place rename it or change its
/// address; [more] after them (a block's own lines)
Future<void> showFavoriteMenu(BuildContext context, WidgetRef ref, FavoriteTarget target, {List<FavoriteMenuItem> more = const []}) async {
  HapticFeedback.mediumImpact();
  final saved = _saved(ref, target);
  final place = saved is Favorite && saved.kind != FavoriteKind.stop && saved.kind != FavoriteKind.line ? saved : null;
  final name = place == null ? favoriteName(ref, target) : savedPlaceName(place);
  final action = await showModalBottomSheet<VoidCallback>(
    context: context,
    // Above the whole app, not inside the panel or the bottom sheet
    useRootNavigator: true,
    showDragHandle: true,
    // As high as its lines, scrolled when they don't fit (landscape, large text)
    isScrollControlled: true,
    builder: (context) {
      final theme = Theme.of(context);
      return SafeArea(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                title: Text(name, style: theme.textTheme.titleSmall),
                subtitle: place != null && place.kind != FavoriteKind.place && place.label != null ? Text(place.label!) : null,
              ),
              ListTile(
                leading: Icon(saved == null ? Icons.star_border : Icons.star, color: saved == null ? null : context.colors.warning),
                title: Text(saved == null ? context.l10n.favoriteAdd : context.l10n.favoriteRemove),
                onTap: () => Navigator.pop(context, () => toggleFavorite(context, ref, target)),
              ),
              if (place != null && place.kind == FavoriteKind.place)
                ListTile(
                  leading: const Icon(Icons.drive_file_rename_outline),
                  title: Text(context.l10n.favoriteRename),
                  onTap: () => Navigator.pop(context, () => renamePlace(context, ref, place)),
                ),
              if (place != null)
                ListTile(
                  leading: const Icon(Icons.edit_location_alt_outlined),
                  title: Text(context.l10n.editAddress),
                  onTap: () => Navigator.pop(context, () => moveSavedPlace(context, ref, place)),
                ),
              for (final item in more)
                ListTile(leading: Icon(item.icon), title: Text(item.label), onTap: () => Navigator.pop(context, item.onTap)),
            ],
          ),
        ),
      );
    },
  );
  if (action != null && context.mounted) {
    action();
  }
}
