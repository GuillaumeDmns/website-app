import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:home_widget/home_widget.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/routes.dart';
import '../../app/theme.dart';
import '../../core/api/api_providers.dart';
import '../../core/api/models.dart';
import '../../core/location/location_providers.dart' show nowProvider;
import '../../core/offline/offline_cache.dart';
import '../../core/utils/time_format.dart';
import '../../core/widgets/async_view.dart';
import '../../core/widgets/line_badge.dart';
import '../../core/widgets/ui.dart';
import '../../l10n/l10n.dart';
import '../favorites/favorites_controller.dart';
import '../lines/line_screen.dart' show leaves, lineDetailProvider;
import 'android_widgets.dart';

/// The stops of a query, nothing else (the widget shows a stop's departures). Without the user's position: the widget's
/// stop is the user's choice, and asking for the location here would open the system's prompt.
final _stopResultsProvider = FutureProvider.autoDispose.family<List<PlaceResult>, String>((ref, query) async {
  final result = await ref.mobilityApi.search(query);
  return [for (final place in result.places) if (place.type == PlaceType.stopArea) place];
});

/// The departures of the stop chosen, for its lines
final _stopDirectionsProvider = FutureProvider.autoDispose.family<StopDepartures, String>(
  (ref, stopId) => ref.mobilityApi.stopDepartures(stopId, limit: 5),
);

/// Whether the widget can say how long until a departure (it is drawn again every minute: Android's exact alarms)
final widgetTimeLeftProvider = FutureProvider.autoDispose<bool>((ref) => widgetBridge.canShowTimeLeft());

/// Seam for the tests: the native side of the widget's settings
abstract class WidgetBridge {
  Future<bool> canShowTimeLeft();
  Future<void> askTimeLeft();
}

class _NativeWidgetBridge implements WidgetBridge {
  static const _channel = MethodChannel('com.guillaumedamiens.app/widget');

  @override
  Future<bool> canShowTimeLeft() async {
    try {
      return await _channel.invokeMethod<bool>('canShowTimeLeft') ?? false;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<void> askTimeLeft() async {
    try {
      await _channel.invokeMethod<void>('askTimeLeft');
    } catch (_) {}
  }
}

WidgetBridge widgetBridge = _NativeWidgetBridge();

/// Chooses what an Android home screen widget shows (design 2): the stop (favorite stops first, then a search), then,
/// if the user wants, the lines among its departures, and for each line kept one of its directions (audit W1). Opened by Android when the widget is placed or
/// reconfigured ([configure]: the page ends the system's setup), and from a widget without stop.
class WidgetSetupScreen extends ConsumerStatefulWidget {
  const WidgetSetupScreen({super.key, required this.widgetId, this.configure = false});

  final int widgetId;
  final bool configure;

  @override
  ConsumerState<WidgetSetupScreen> createState() => _WidgetSetupScreenState();
}

class _WidgetSetupScreenState extends ConsumerState<WidgetSetupScreen> {
  final _controller = TextEditingController();
  Timer? _debounce;
  String _query = '';

  /// The stop chosen (id, name); null while choosing it
  ({String id, String name})? _stop;

  /// Ids of the lines kept; null: all of them
  Set<String>? _lines;

  /// Per line id kept, its one direction shown; a line without: both ways
  var _directions = <String, WidgetDirection>{};
  bool _saving = false;

  late final _lifecycle = AppLifecycleListener(onResume: () => ref.invalidate(widgetTimeLeftProvider));

  @override
  void initState() {
    super.initState();
    _lifecycle;
    // Reconfigured: from what it shows, unless its stop no longer exists: another one to choose
    readWidgetChoice(widget.widgetId).then((choice) {
      if (choice != null && !choice.gone && mounted && _stop == null) {
        setState(() {
          _stop = (id: choice.stopId, name: choice.stopName);
          _lines = choice.lines;
          _directions = {...choice.directions};
        });
      }
    }).catchError((Object _) {});
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    _debounce?.cancel();
    _controller.dispose();
    super.dispose();
  }

  void _onChanged(String value) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 300), () {
      if (mounted) {
        setState(() => _query = value.trim());
      }
    });
  }

  void _choose(String id, String name) => setState(() {
        _stop = (id: id, name: name);
        _lines = null;
        _directions = {};
      });

  /// [ids]: one line as the traveller sees it (the RER D and R come under two ids, from the RATP and the SNCF)
  void _toggle(Set<String> ids) => setState(() {
        final kept = {...?_lines};
        if (_lines == null) {
          _lines = ids;
        } else if (kept.containsAll(ids)) {
          kept.removeAll(ids);
          _directions = {..._directions}..removeWhere((id, _) => ids.contains(id));
          _lines = kept.isEmpty ? null : kept;
        } else {
          _lines = {...kept, ...ids};
        }
      });

  void _leave() {
    if (widget.configure) {
      // Android removes the widget placed without a stop
      SystemNavigator.pop();
    } else if (context.canPop()) {
      context.pop();
    } else {
      context.go(Routes.home);
    }
  }

  Future<void> _save(StopDepartures departures) async {
    final stop = _stop!;
    setState(() => _saving = true);
    HapticFeedback.lightImpact();
    await saveWidgetChoice(
      widget.widgetId,
      WidgetChoice(
        stopId: stop.id,
        stopName: stop.name,
        lines: _lines,
        directions: _lines == null ? const {} : {for (final entry in _directions.entries) if (_lines!.contains(entry.key)) entry.key: entry.value},
      ),
      departures,
      keptAt: ref.read(offlineProvider),
    );
    if (!mounted) {
      return;
    }
    if (widget.configure) {
      await HomeWidget.finishHomeWidgetConfigure();
    } else {
      context.go(Routes.home);
    }
  }

  @override
  Widget build(BuildContext context) {
    final stop = _stop;
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) {
          return;
        }
        if (_stop != null) {
          setState(() => _stop = null);
        } else {
          _leave();
        }
      },
      child: Scaffold(
        backgroundColor: Theme.of(context).scaffoldBackgroundColor,
        body: SafeArea(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(4, 8, 16, 0),
                child: Row(
                  children: [
                    IconButton(
                      tooltip: stop == null ? context.l10n.close : context.l10n.back,
                      icon: Icon(stop == null ? Icons.close : Icons.arrow_back),
                      onPressed: () => stop == null ? _leave() : setState(() => _stop = null),
                    ),
                    Expanded(
                      child: Semantics(header: true, child: Text(
                        stop?.name ?? context.l10n.widgetSetupTitle,
                        style: Theme.of(context).textTheme.titleLarge,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      )),
                    ),
                  ],
                ),
              ),
              Expanded(child: stop == null ? _stopChoice(context) : _lineChoice(context, stop.id)),
            ],
          ),
        ),
      ),
    );
  }

  Widget _stopChoice(BuildContext context) {
    final favorites = [
      for (final favorite in ref.watch(favoritesProvider).value ?? const <Favorite>[])
        if (favorite.kind == FavoriteKind.stop && favorite.stopAreaId != null) favorite,
    ];
    final searching = _query.length >= 2;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
          child: TextField(
            controller: _controller,
            autofocus: favorites.isEmpty,
            onChanged: _onChanged,
            textInputAction: TextInputAction.search,
            decoration: InputDecoration(
              hintText: context.l10n.widgetSetupHint,
              prefixIcon: const Icon(Icons.search),
            ),
          ),
        ),
        Expanded(
          child: searching
              ? AsyncView(
                  value: ref.watch(_stopResultsProvider(_query)),
                  onRetry: () => ref.invalidate(_stopResultsProvider(_query)),
                  data: (stops) => stops.isEmpty
                      ? Padding(padding: const EdgeInsets.all(24), child: Text(context.l10n.noResults))
                      : ListView(
                          padding: const EdgeInsets.only(bottom: 24),
                          children: [
                            for (final stop in stops)
                              _StopTile(name: stop.name, lines: stop.lines, onTap: () => _choose(stop.id, stop.name)),
                          ],
                        ),
                )
              : ListView(
                  padding: const EdgeInsets.only(bottom: 24),
                  children: [
                    if (favorites.isNotEmpty) ...[
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
                        child: Text(context.l10n.widgetSetupFavorites, style: Theme.of(context).textTheme.titleSmall),
                      ),
                      for (final favorite in favorites)
                        _StopTile(
                          name: favorite.stop?.name ?? favorite.label ?? '',
                          lines: favorite.stop?.lines ?? const [],
                          favorite: true,
                          onTap: () => _choose(favorite.stopAreaId!, favorite.stop?.name ?? favorite.label ?? ''),
                        ),
                    ] else
                      Padding(
                        padding: const EdgeInsets.all(24),
                        child: Text(
                          context.l10n.widgetSetupEmpty,
                          textAlign: TextAlign.center,
                          style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant),
                        ),
                      ),
                  ],
                ),
        ),
      ],
    );
  }

  Widget _lineChoice(BuildContext context, String stopId) {
    final value = ref.watch(_stopDirectionsProvider(stopId));
    return AsyncView(
      value: value,
      onRetry: () => ref.invalidate(_stopDirectionsProvider(stopId)),
      data: (departures) {
        // Each line once, in the stop's order, by what it is called: a train line's ids of the RATP and the SNCF together
        final lines = <String, ({LineSummary line, Set<String> ids})>{};
        for (final line in departures.lines) {
          final mode = line.line.mode.isRail ? 'rail' : line.line.mode.name;
          final key = '$mode:${line.line.name ?? line.line.id}';
          final known = lines[key];
          lines[key] = (line: known?.line ?? line.line, ids: {...?known?.ids, line.line.id});
        }
        final timeLeft = ref.watch(widgetTimeLeftProvider).value;
        final scheme = Theme.of(context).colorScheme;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: ListView(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
                children: [
                  if (timeLeft == false)
                    AppCard(
                      onTap: () => widgetBridge.askTimeLeft(),
                      child: Row(
                        children: [
                          IconBubble(Icons.timer_outlined, color: scheme.primary),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(context.l10n.widgetTimeLeftTitle, style: Theme.of(context).textTheme.titleSmall),
                                const SizedBox(height: 2),
                                Text(context.l10n.widgetTimeLeftBody,
                                    style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 13)),
                              ],
                            ),
                          ),
                          const Icon(Icons.chevron_right),
                        ],
                      ),
                    ),
                  if (lines.isNotEmpty) ...[
                    SectionTitle(context.l10n.widgetSetupPreview, padding: const EdgeInsets.fromLTRB(0, 16, 0, 8)),
                    WidgetPreview(
                      stopName: _stop!.name,
                      departures: departures,
                      lines: _lines,
                      directions: _directions,
                      timeLeft: timeLeft ?? false,
                    ),
                  ],
                  SectionTitle(context.l10n.widgetSetupLines, padding: const EdgeInsets.fromLTRB(0, 16, 0, 8)),
                  if (lines.isEmpty)
                    Text(context.l10n.widgetSetupNoLine, style: TextStyle(color: scheme.onSurfaceVariant))
                  else
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        FilterChip(
                          label: Text(context.l10n.widgetSetupAll),
                          selected: _lines == null,
                          onSelected: (_) => setState(() {
                            _lines = null;
                            _directions = {};
                          }),
                        ),
                        // The badge alone: a line in all its directions
                        for (final (:line, :ids) in lines.values)
                          FilterChip(
                            tooltip: line.label,
                            // Its mode beside a badge another line shares (the replacement buses of the RER D: "D")
                            label: lines.values.where((other) => other.line.name == line.name).length > 1
                                ? Row(mainAxisSize: MainAxisSize.min, children: [
                                    LineBadge(line, size: 24),
                                    const SizedBox(width: 6),
                                    Text(line.mode.label),
                                  ])
                                : LineBadge(line, size: 24),
                            selected: _lines?.containsAll(ids) ?? false,
                            onSelected: (_) => _toggle(ids),
                          ),
                      ],
                    ),
                  // Each line kept: which way, when more than one leaves this stop
                  for (final (:line, :ids) in lines.values)
                    if (_lines?.containsAll(ids) ?? false)
                      _DirectionChoice(
                        stopId: stopId,
                        line: line,
                        chosen: _directions[ids.first]?.id,
                        onChanged: (direction) => setState(() {
                          _directions = {..._directions}..removeWhere((id, _) => ids.contains(id));
                          if (direction != null) {
                            _directions.addAll({for (final id in ids) id: direction});
                          }
                        }),
                      ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
              child: switch ((
                TextButton(
                  onPressed: () => setState(() => _stop = null),
                  child: Text(context.l10n.widgetSetupChange),
                ),
                FilledButton(
                  onPressed: _saving ? null : () => _save(departures),
                  child: Text(context.l10n.widgetSetupConfirm, textAlign: TextAlign.center),
                ),
              )) {
                // Side by side, a large text left the button its name on three lines, cut by its round ends
                (final change, final confirm) when MediaQuery.textScalerOf(context).scale(14) > 14 * 1.25 =>
                  Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [confirm, change]),
                // The theme's buttons take the whole width they are given
                (final change, final confirm) => Row(children: [change, const SizedBox(width: 12), Expanded(child: confirm)]),
              },
            ),
          ],
        );
      },
    );
  }
}

/// The widget as it will be with what is chosen under it, from the departures the page has already: its look at its first
/// size (`NextDepartures.kt`: two rows in large, more in smaller ones), its times as the widget can say them
/// ([timeLeft]: "4 min", else the clock time)
@visibleForTesting
class WidgetPreview extends ConsumerWidget {
  const WidgetPreview({
    super.key,
    required this.stopName,
    required this.departures,
    required this.lines,
    required this.directions,
    required this.timeLeft,
  });

  final String stopName;
  final StopDepartures departures;
  final Set<String>? lines;
  final Map<String, WidgetDirection> directions;
  final bool timeLeft;

  static const _maxRows = 4;
  static const _maxLargeRows = 2;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final now = ref.watch(nowProvider).value ?? DateTime.now();
    final l10n = context.l10n;
    final scheme = Theme.of(context).colorScheme;
    int minutes(Departure departure) => departure.time.difference(now).inMinutes;
    String label(Departure departure, {bool? inMinutes}) => switch (minutes(departure)) {
          < 1 when inMinutes ?? timeLeft => '<\u00a0${l10n.minutesShort(1)}',
          final left when left < 60 && (inMinutes ?? timeLeft) => l10n.minutesShort(left),
          _ => formatClock(departure.time),
        };
    // One unit in the sentence, as on the widget
    String? then(List<Departure> following) {
      final inMinutes = timeLeft && following.every((departure) => minutes(departure) < 60);
      final labels = [for (final departure in following) label(departure, inMinutes: inMinutes)];
      return labels.isEmpty ? null : l10n.thenDepartures(labels.join(' ${l10n.and} '));
    }

    final rows = [
      for (final group in widgetDepartures(departures, lines: lines, directions: directions))
        if (group.upcoming.where((departure) => departure.time.isAfter(now)).toList() case final upcoming when upcoming.isNotEmpty)
          (line: group.line, upcoming: upcoming),
    ];
    final large = rows.length <= _maxLargeRows;
    // The following time leaves its room to the destination with a large text
    final roomForNext = MediaQuery.textScalerOf(context).scale(14) <= 14 * 1.25;
    return Container(
      decoration: BoxDecoration(
        color: context.colors.card,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: scheme.outlineVariant),
      ),
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // The page's title says it already
          ExcludeSemantics(
            child: Text(
              stopName,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
            ),
          ),
          const SizedBox(height: 4),
          if (rows.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Text(l10n.widgetNoDeparture, style: TextStyle(color: scheme.onSurfaceVariant)),
            ),
          for (final (:line, :upcoming) in rows.take(_maxRows))
            Padding(
              padding: EdgeInsets.symmetric(vertical: large ? 6 : 4),
              child: MergeSemantics(
                child: Row(
                  children: [
                    // The destinations in line, whatever the badges' widths
                    ConstrainedBox(
                      constraints: BoxConstraints(minWidth: large ? 34 : 29),
                      child: Align(
                        alignment: AlignmentDirectional.centerStart,
                        widthFactor: 1,
                        child: LineBadge(line.line, size: large ? 26 : 22),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(line.destination, maxLines: 1, overflow: TextOverflow.ellipsis),
                          if (large)
                            if (then(upcoming.skip(1).take(2).toList()) case final following?)
                              Text(following, style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant)),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      label(upcoming.first),
                      style: TextStyle(
                        fontSize: large ? 20 : 16,
                        fontWeight: FontWeight.w600,
                        color: upcoming.first.late
                            ? context.colors.delayed
                            : upcoming.first.realtime
                                ? context.colors.live
                                : null,
                      ),
                    ),
                    if (!large && roomForNext)
                      ConstrainedBox(
                        constraints: const BoxConstraints(minWidth: 52),
                        child: Text(
                          upcoming.skip(1).map(label).where((text) => text != label(upcoming.first)).firstOrNull ?? '',
                          textAlign: TextAlign.end,
                          style: TextStyle(fontSize: 13, color: scheme.onSurfaceVariant),
                        ),
                      ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _StopTile extends StatelessWidget {
  const _StopTile({required this.name, required this.lines, required this.onTap, this.favorite = false});

  final String name;
  final List<LineSummary> lines;
  final VoidCallback onTap;
  final bool favorite;

  @override
  Widget build(BuildContext context) => ListTile(
        leading: IconBubble(
          favorite ? Icons.star_rounded : Icons.directions_transit,
          color: favorite ? context.colors.warning : Theme.of(context).colorScheme.primary,
        ),
        title: Text(name),
        subtitle: lines.isEmpty
            ? null
            : Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Wrap(spacing: 4, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: stopLineBadges(context, lines)),
              ),
        onTap: onTap,
      );
}

/// The directions of a line leaving [stopId], as they show on its departures: each named after where it goes from
/// there ([WidgetDirection.towards]: every stop after this one, a short train's end included)
@visibleForTesting
List<({WidgetDirection direction, List<String> destinations})> directionsLeaving(LineDetail detail, String stopId) => [
      for (final direction in detail.directions)
        if (direction.branches.where((branch) => leaves(branch, stopId)).toList() case final branches when branches.isNotEmpty)
          (
            direction: WidgetDirection(
              id: direction.directionId,
              towards: {
                for (final branch in branches) ...[
                  branch.headsign,
                  for (final stop in branch.stops.skip(branch.stops.indexWhere((stop) => stop.id == stopId) + 1)) stop.name,
                ],
              }.toList(),
            ),
            // Its termini from here, the busiest first
            destinations: ({for (final branch in branches..sort((a, b) => b.tripCount.compareTo(a.tripCount))) branch.headsign}).toList(),
          ),
    ];

/// Which way a line kept goes on the widget: both, or one of the directions leaving the stop (its termini named);
/// nothing when only one leaves (a terminus)
class _DirectionChoice extends ConsumerWidget {
  const _DirectionChoice({required this.stopId, required this.line, required this.chosen, required this.onChanged});

  final String stopId;
  final LineSummary line;

  /// The direction chosen; null: both ways
  final int? chosen;
  final ValueChanged<WidgetDirection?> onChanged;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final detail = ref.watch(lineDetailProvider(line.id)).value;
    final directions = detail == null ? const <({WidgetDirection direction, List<String> destinations})>[] : directionsLeaving(detail, stopId);
    if (directions.length < 2) {
      return const SizedBox.shrink();
    }
    String towards(List<String> destinations) => context.l10n.towards(
          destinations.length > 2 ? '${destinations.take(2).join(', ')}…' : destinations.join(', '),
        );
    return Padding(
      padding: const EdgeInsets.only(top: 16),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(padding: const EdgeInsets.only(top: 6), child: LineBadge(line, size: 24)),
          const SizedBox(width: 12),
          Expanded(
            child: Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                ChoiceChip(
                  label: Text(context.l10n.widgetSetupBothWays),
                  selected: chosen == null,
                  onSelected: (_) => onChanged(null),
                ),
                for (final (:direction, :destinations) in directions)
                  ChoiceChip(
                    label: Text(towards(destinations), maxLines: 2, overflow: TextOverflow.ellipsis),
                    selected: chosen == direction.id,
                    onSelected: (_) => onChanged(direction),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
