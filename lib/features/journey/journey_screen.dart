import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:latlong2/latlong.dart';

import '../../app/routes.dart';
import '../../app/shell.dart';
import '../../core/api/models.dart';
import '../../core/utils/mode_kind.dart';
import '../../core/location/location_providers.dart';
import '../../core/map/map_overlay.dart';
import '../../core/utils/paris_time.dart';
import '../../core/utils/time_format.dart';
import '../../core/widgets/async_view.dart';
import '../../core/widgets/ui.dart';
import '../../l10n/l10n.dart';
import '../daily_trips/daily_trips.dart';
import '../favorites/favorite_star.dart';
import '../home/home_blocks.dart';
import 'journey_labels.dart';
import 'journey_preferences.dart';
import 'journey_providers.dart';
import 'journey_request.dart';
import 'journey_retime.dart';
import 'widgets/journey_card.dart';
import 'station_accesses.dart';
import 'widgets/journey_map.dart';
import 'widgets/journey_options_sheet.dart';
import 'widgets/journey_time_sheet.dart';
import 'widgets/ride_alerts.dart';
import '../../app/theme.dart';

/// Option shown on the map, per search (the first one, "Suggéré", until another is chosen)
class _SelectedOption extends Notifier<int> {
  _SelectedOption(this.request);

  final JourneyRequest request;

  @override
  int build() => 0;

  void select(int index) => state = index;
}

final _selectedOptionProvider = NotifierProvider.autoDispose.family<_SelectedOption, int, JourneyRequest>(
  _SelectedOption.new,
);

/// Journey search: from / to, time, options, and the resulting options.
class JourneyScreen extends ConsumerWidget {
  const JourneyScreen({super.key, required this.request, this.saveTrip = false});

  final JourneyRequest request;

  /// Opened to choose a daily trip (audit H2): "Choisir ce trajet" on each option, kept as the search changes
  final bool saveTrip;

  /// A time passed by now goes back to "Maintenant" whatever else changes
  void _update(BuildContext context, JourneyRequest next) =>
      context.replace(Routes.journey(next.withoutPastTime(DateTime.now()), save: saveTrip));

  Future<void> _pickPlace(BuildContext context, {required bool from}) async {
    // Not the context after the await: this page may have been rebuilt while the search was shown
    final router = GoRouter.of(context);
    final place = await router.push<JourneyPlace>(
      Routes.pickPlace(from ? currentL10n.journeyFrom : currentL10n.journeyTo),
    );
    if (place != null) {
      router.replace(Routes.journey((from ? request.copyWith(from: place) : request.copyWith(to: place)).withoutPastTime(DateTime.now()),
          save: saveTrip));
    }
  }

  /// Keeps [journey] as a daily trip and goes back to where the search was opened (the home page), the trip there
  Future<void> _chooseTrip(BuildContext context, WidgetRef ref, JourneyOption journey) async {
    HapticFeedback.mediumImpact();
    final messenger = ScaffoldMessenger.of(context);
    final router = GoRouter.of(context);
    await ref.read(dailyTripsProvider.notifier).save(journey, request);
    await ref.read(homeLayoutProvider.notifier).starred(const TripsBlock().hideKey);
    final name = favoriteName(ref, TripTarget(journey, request));
    if (router.canPop()) {
      router.pop();
    } else {
      router.go(Routes.home);
    }
    // Said on the page the trip is on, once there (a page's messages go with it)
    await WidgetsBinding.instance.endOfFrame;
    await WidgetsBinding.instance.endOfFrame;
    messenger.showSnackBar(SnackBar(content: Text(currentL10n.favoriteAddedNamed(name))));
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final now = ref.watch(nowProvider).value ?? DateTime.now();
    final plan = request.isComplete ? ref.watch(journeyPlanProvider(request)) : null;
    final user = ref.watch(userLocationProvider).value;

    LatLng? point(JourneyPlace? place) => place == null
        ? null
        : place.isCurrentLocation
        ? user
        : place.lat != null
        ? LatLng(place.lat!, place.lon!)
        : null;
    final journeys = plan?.value?.journeys ?? const <JourneyOption>[];
    // Each option as its detail shows it, the same duration and arrival: its rides on their real departures (the
    // detail's lists, shared with it), then in the order they arrive, each way once with its later departures
    final lookup = watchRides(ref, now);
    final retimed = [for (final journey in journeys) retimeJourney(journey, lookup: lookup, now: now).journey];
    final options = [
      for (final option in byWay(byArrival(retimed)))
        (
          index: option.index,
          planned: journeys[option.index],
          shown: option.journey,
          later: [for (final later in option.later) (index: later.index, departure: later.journey.departure)],
        ),
    ];
    // Step-free journeys: the elevators out of order on each option's way
    final elevatorsOut = {
      if (request.wheelchair)
        for (final (index, journey) in retimed.indexed) index: [for (final outage in watchElevatorOutages(ref, journey)) outage.stop],
    };
    final selectedIndex = ref
        .watch(_selectedOptionProvider(request))
        .clamp(0, journeys.isEmpty ? 0 : journeys.length - 1);
    final selectedJourney = journeys.isEmpty ? null : retimed[selectedIndex];

    return MapOverlayScope(
      overlay: selectedJourney != null
          ? journeyOverlay(
              context,
              selectedJourney,
              stations: journeyStationAccesses(selectedJourney, watchStationEntrances(ref, selectedJourney)),
            )
          : MapOverlay(
              pins: [
                if (point(request.from) case final from?) MapPin(point: from, color: Theme.of(context).colorScheme.primary, size: 16),
                if (point(request.to) case final to?)
                  MapPin(point: to, color: Theme.of(context).colorScheme.error, icon: Icons.place, size: 24),
              ],
              fit: [?point(request.from), ?point(request.to)],
            ),
      // The search stays at the top, like Citymapper, and drags the sheet; the options scroll below it and drive the
      // sheet as the home page's list does (up to its highest first, down to the map)
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SheetDragArea(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(padding: const EdgeInsets.fromLTRB(4, 8, 16, 0), child: _Header(
                  request: request,
                  onBack: () => context.canPop() ? context.pop() : context.go(Routes.home),
                  onPickFrom: () => _pickPlace(context, from: true),
                  onPickTo: () => _pickPlace(context, from: false),
                  onSwap: () => _update(context, request.swapped()),
                )),
                // When, then how, on one row scrolled sideways: the time, step-free journeys, the options, the modes
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 10, 0, 8),
                  child: _Filters(request: request, onChanged: (next) => _update(context, next)),
                ),
              ],
            ),
          ),
          Expanded(
            child: ListView(
              controller: PanelScrollScope.of(context),
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
              children: [
                plan == null
                ? Padding(
                    padding: const EdgeInsets.all(24),
                    child: Text(context.l10n.chooseFromTo, textAlign: TextAlign.center),
                  )
                : AsyncView(
                    value: plan,
                    onRetry: () => ref.invalidate(journeyPlanProvider(request)),
                    data: (plan) => _Results(
                      plan: plan,
                      options: options,
                      elevatorsOut: elevatorsOut,
                      now: now,
                      selectedIndex: selectedIndex,
                      onSelect: (index) => ref.read(_selectedOptionProvider(request).notifier).select(index),
                      onOpen: (journey) {
                        ref.read(selectedJourneyProvider.notifier).select(journey, request);
                        context.push(Routes.journeyDetailOf(request, journey));
                      },
                      onChoose: saveTrip ? (journey) => _chooseTrip(context, ref, journey) : null,
                      onPage: (cursor) => _update(
                        context,
                        request.copyWith(datetime: () => cursor.datetime, arriveBy: cursor.arriveBy),
                      ),
                      onEveryMode: request.modes.isEmpty ? null : () => _update(context, request.copyWith(modes: const {})),
                      searchedAt: request.datetime ?? now,
                      onShift: (by) => _update(
                        context,
                        request.copyWith(datetime: () => (request.datetime ?? DateTime.now()).add(by)),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _Header extends StatelessWidget {
  const _Header({
    required this.request,
    required this.onBack,
    required this.onPickFrom,
    required this.onPickTo,
    required this.onSwap,
  });

  final JourneyRequest request;
  final VoidCallback onBack;
  final VoidCallback onPickFrom;
  final VoidCallback onPickTo;
  final VoidCallback onSwap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Row(
      children: [
        IconButton(tooltip: context.l10n.back, icon: const Icon(Icons.arrow_back), onPressed: onBack),
        Expanded(
          // The page's title for a screen reader, which shows none
          child: Semantics(container: true, explicitChildNodes: true, header: true, label: context.l10n.settingsJourneys, child: Card(
            clipBehavior: Clip.antiAlias,
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    children: [
                      _PlaceField(
                        label: context.l10n.journeyFrom,
                        place: request.from,
                        icon: Icons.trip_origin,
                        color: scheme.primary,
                        onTap: onPickFrom,
                        connector: _Connector.below,
                      ),
                      const Divider(indent: 44),
                      _PlaceField(
                        label: context.l10n.journeyTo,
                        place: request.to,
                        icon: Icons.place,
                        color: context.colors.cancelled,
                        onTap: onPickTo,
                        connector: _Connector.above,
                      ),
                    ],
                  ),
                ),
                _SwapButton(onSwap: onSwap),
              ],
            ),
          )),
        ),
      ],
    );
  }
}

/// Where a place row's dot is joined by the dotted line between the start and the end
enum _Connector { above, below }

class _PlaceField extends StatelessWidget {
  const _PlaceField({
    required this.label,
    required this.place,
    required this.icon,
    required this.color,
    required this.onTap,
    required this.connector,
  });

  final String label;
  final JourneyPlace? place;
  final IconData icon;
  final Color color;
  final VoidCallback onTap;
  final _Connector connector;

  @override
  Widget build(BuildContext context) {
    final muted = context.colors.muted;
    final dots = Expanded(
      child: Center(child: Container(width: 2, color: connector == _Connector.above ? muted.withValues(alpha: 0.4) : Colors.transparent)),
    );
    final dotsBelow = Expanded(
      child: Center(child: Container(width: 2, color: connector == _Connector.below ? muted.withValues(alpha: 0.4) : Colors.transparent)),
    );
    // Which end it is, which only its icon shows
    return Semantics(button: true, label: [label, ?place?.name].join(', '), onTap: onTap, excludeSemantics: true, child: InkWell(
      onTap: onTap,
      child: SizedBox(
        height: MediaQuery.textScalerOf(context).scale(48),
        child: Row(
          children: [
            SizedBox(
              width: 44,
              child: Column(
                children: [
                  dots,
                  Icon(place?.isCurrentLocation == true ? Icons.my_location : icon, size: 18, color: color),
                  dotsBelow,
                ],
              ),
            ),
            Expanded(
              child: Text(
                place?.name ?? label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: place == null ? muted : null, fontWeight: FontWeight.w500, fontSize: 16),
              ),
            ),
          ],
        ),
      ),
    ));
  }
}


/// Swaps the start and the destination, the arrows turning
class _SwapButton extends StatefulWidget {
  const _SwapButton({required this.onSwap});

  final VoidCallback onSwap;

  @override
  State<_SwapButton> createState() => _SwapButtonState();
}

class _SwapButtonState extends State<_SwapButton> {
  double _turns = 0;

  @override
  Widget build(BuildContext context) => IconButton(
        tooltip: context.l10n.swap,
        icon: AnimatedRotation(
          turns: _turns,
          duration: const Duration(milliseconds: 250),
          curve: Curves.easeOutCubic,
          child: Icon(Icons.swap_vert, color: context.colors.muted),
        ),
        onPressed: () {
          setState(() => _turns += 0.5);
          widget.onSwap();
        },
      );
}

/// When and how, in one row scrolled sideways, each option once and in one form: the time ("Maintenant", opening
/// "Quand partir ?", the only place a time is chosen), step-free journeys and the walking speed as round buttons, then
/// Vélib and the modes to avoid in one tap.
class _Filters extends ConsumerWidget {
  const _Filters({required this.request, required this.onChanged});

  final JourneyRequest request;
  final ValueChanged<JourneyRequest> onChanged;

  String get _time {
    final datetime = request.datetime;
    if (datetime == null) {
      return currentL10n.nowShort;
    }
    final clock = parisTime(datetime);
    final sameDay = dayOf(clock) == dayOf(parisTime(DateTime.now()));
    final day = sameDay ? '' : '${DateFormat.Md(currentL10n.localeName).format(clock)} ';
    final time = '$day${formatClock(datetime)}';
    return request.arriveBy ? currentL10n.arriveByTime(time) : currentL10n.leaveAtTime(time);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    // Kept for the next searches as soon as chosen, until turned off: who travels in a wheelchair always does
    void wheelchair(bool on) {
      ref.read(journeyPreferencesProvider.notifier).saveWheelchair(on);
      onChanged(request.copyWith(wheelchair: on));
    }
    final round = IconButton.styleFrom(
      backgroundColor: context.colors.card,
      side: BorderSide(color: context.colors.controlOutline),
      visualDensity: VisualDensity.compact,
    );
    // Few chips: all built (scrolled to when focused or tapped)
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: [
          ActionChip(
            tooltip: context.l10n.timeSheetTitle,
            avatar: const Icon(Icons.schedule, size: 18),
            label: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(_time, style: const TextStyle(fontWeight: FontWeight.w600)),
                Icon(Icons.expand_more, size: 18, color: context.colors.muted),
              ],
            ),
            labelPadding: const EdgeInsets.only(left: 2),
            onPressed: () async {
              final next = await showJourneyTimeSheet(context, request);
              if (next != null) {
                onChanged(next);
              }
            },
          ),
          const SizedBox(width: 8),
          // Step-free journeys in one tap
          request.wheelchair
              ? IconButton.filled(
                  tooltip: context.l10n.wheelchairJourneysOn,
                  visualDensity: VisualDensity.compact,
                  icon: const Icon(Icons.accessible_forward, size: 20),
                  onPressed: () => wheelchair(false),
                )
              : IconButton(
                  tooltip: context.l10n.wheelchairJourneys,
                  style: round,
                  icon: const Icon(Icons.accessible_forward, size: 20),
                  onPressed: () => wheelchair(true),
                ),
          const SizedBox(width: 4),
          // The walking speed, alone in its sheet: a dot when it isn't the usual one
          Badge(
            isLabelVisible: request.walkingSpeed != WalkingSpeed.normal,
            offset: const Offset(-4, 4),
            child: IconButton(
              tooltip: context.l10n.walkingSpeed,
              style: round,
              icon: const Icon(Icons.directions_walk, size: 20),
              onPressed: () async {
                final next = await showJourneyOptions(context, request);
                if (next != null) {
                  onChanged(next);
                }
              },
            ),
          ),
          const SizedBox(width: 8),
          // A Vélib option added to the results
          FilterChip(
            avatar: const Icon(Icons.pedal_bike, size: 18),
            label: Text(context.l10n.journeyBikeShare),
            selected: request.bikeShare,
            showCheckmark: false,
            onSelected: (selected) => onChanged(request.copyWith(bikeShare: selected)),
          ),
          const SizedBox(height: 24, child: VerticalDivider(width: 20)),
          // The modes to do without, each on its own: nothing chosen is every mode, a tap crosses one out, another
          // tap brings it back; the last one left can't be crossed out
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: Text(context.l10n.avoidModes, style: theme.textTheme.labelLarge?.copyWith(color: context.colors.muted)),
          ),
          for (final kind in JourneyRequest.choosableKinds) ...[
            _AvoidChip(
              kind: kind,
              avoided: request.avoids(kind),
              onChanged: request.avoids(kind) || request.allowedCount > 1
                  ? (avoided) => onChanged(request.withKind(kind, !avoided))
                  : null,
            ),
            const SizedBox(width: 6),
          ],
          const SizedBox(width: 16),
        ],
      ),
    );
  }
}

/// A kind of the "Éviter" row, split as on the map ([ModeKind]): plain while journeys may use it, dark and crossed
/// out once avoided
class _AvoidChip extends StatelessWidget {
  const _AvoidChip({required this.kind, required this.avoided, required this.onChanged});

  final ModeKind kind;
  final bool avoided;

  /// Null: the only mode left, which can't be avoided
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return FilterChip(
      tooltip: avoided ? context.l10n.modeAvoided(kind.label) : context.l10n.avoidMode(kind.label),
      avatar: avoided ? Icon(Icons.block, size: 16, color: scheme.surface) : null,
      label: Text(kind.label),
      labelStyle: avoided
          ? TextStyle(color: scheme.surface, decoration: TextDecoration.lineThrough, decorationColor: scheme.surface)
          : null,
      selected: avoided,
      selectedColor: scheme.onSurface,
      showCheckmark: false,
      onSelected: onChanged,
    );
  }
}

class _Results extends StatelessWidget {
  const _Results({
    required this.plan,
    required this.options,
    this.elevatorsOut = const {},
    required this.now,
    required this.selectedIndex,
    required this.onSelect,
    required this.onOpen,
    required this.onPage,
    required this.searchedAt,
    required this.onShift,
    this.onEveryMode,
    this.onChoose,
  });

  final JourneyPlan plan;

  /// Opened to choose a daily trip: keeps an option ("Choisir ce trajet", audit H2); null otherwise
  final ValueChanged<JourneyOption>? onChoose;

  /// The plan's options retimed and in the order they arrive, each way once ([byWay]), with their index in the plan
  /// and the same way's later options (their index and when to leave)
  final List<({int index, JourneyOption planned, JourneyOption shown, List<({int index, DateTime departure})> later})> options;

  /// Step-free journeys: by option index, the stops with an elevator out of order
  final Map<int, List<String>> elevatorsOut;
  final DateTime now;
  final int selectedIndex;

  /// Shows the option on the map
  final ValueChanged<int> onSelect;
  final ValueChanged<JourneyOption> onOpen;
  final ValueChanged<PageCursor> onPage;

  /// The time searched for
  final DateTime searchedAt;

  /// Whether searching at [time] is another search: a time passed goes back to now ([JourneyRequest.withoutPastTime]),
  /// "Plus tôt" to one would do nothing
  bool _ahead(DateTime time) => !time.isBefore(now.subtract(const Duration(minutes: 1)));

  /// Moves the search in time (no result: an hour earlier or later)
  final ValueChanged<Duration> onShift;

  /// Searches again without avoiding any mode; null when none is avoided
  final VoidCallback? onEveryMode;

  @override
  Widget build(BuildContext context) {
    final wide = isWideLayout(context);
    final theme = Theme.of(context);
    if (plan.journeys.isEmpty) {
      // Nothing at this time (the night, mostly): another time in one tap
      final hour = DateTime.now().hour;
      const before = Duration(hours: -1);
      return Padding(
        padding: const EdgeInsets.fromLTRB(12, 28, 12, 24),
        child: Column(
          children: [
            Icon(hour >= 1 && hour < 5 ? Icons.bedtime_outlined : Icons.search_off, size: 32, color: context.colors.muted),
            const SizedBox(height: 10),
            Text(context.l10n.noJourneyFound, textAlign: TextAlign.center, style: theme.textTheme.titleSmall),
            const SizedBox(height: 16),
            // One under the other on a small phone with a large text
            Wrap(
              alignment: WrapAlignment.center,
              spacing: 8,
              children: [
                if (_ahead(plan.earlier?.datetime ?? searchedAt.add(before)))
                  OutlinedButton.icon(
                    icon: const Icon(Icons.chevron_left, size: 18),
                    label: Text(context.l10n.journeyEarlier),
                    onPressed: () => plan.earlier != null ? onPage(plan.earlier!) : onShift(before),
                  ),
                OutlinedButton.icon(
                  iconAlignment: IconAlignment.end,
                  icon: const Icon(Icons.chevron_right, size: 18),
                  label: Text(context.l10n.journeyLater),
                  onPressed: () => plan.later != null ? onPage(plan.later!) : onShift(const Duration(hours: 1)),
                ),
              ],
            ),
            // The modes avoided may be why
            if (onEveryMode case final onEveryMode?) ...[
              const SizedBox(height: 4),
              TextButton(onPressed: onEveryMode, child: Text(context.l10n.searchEveryMode)),
            ],
          ],
        ),
      );
    }

    // What sets each option apart, from the list shown: no category titles between the cards
    final fares = faresDiffer(plan.journeys);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Opened from "Enregistrer le trajet": what to do here
        if (onChoose != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 4, 0, 4),
            child: NoticeLine(icon: Icons.star_border, text: context.l10n.dailyTripChooseHint),
          ),
        // How they are sorted, which the durations don't say
        if (options.length > 1)
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 4, 0, 0),
            child: Text(context.l10n.journeysByArrival, style: theme.textTheme.bodySmall?.copyWith(color: context.colors.muted)),
          ),
        for (final (:index, :planned, :shown, :later) in options) ...[
          const SizedBox(height: 8),
          // Like Citymapper, a tap opens the option, its detail showing it on the map; next to the map (wide layout),
          // hovering shows it there first
          JourneyCard(
            journey: shown,
            now: now,
            selected: wide && (index == selectedIndex || later.any((other) => other.index == selectedIndex)),
            // What sets it apart from the others: nothing to say of a single option
            tag: options.length > 1 ? journeyTag(planned) : null,
            // The same way's next departures, when to leave for them as retimed
            later: [for (final other in later) other.departure],
            showFare: fares,
            elevatorsOut: elevatorsOut[index] ?? const [],
            // As planned: the detail retimes it the same way
            onTap: () => onOpen(planned),
            onHover: () => onSelect(index),
          ),
          // A walk alone is no daily trip: nothing to wait for
          if (onChoose case final choose? when planned.rides.isNotEmpty || planned.sections.any(isBikeShare))
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Align(
                alignment: Alignment.centerRight,
                child: OutlinedButton.icon(
                  icon: Icon(Icons.star_border, size: 18, color: context.colors.warning),
                  label: Text(context.l10n.dailyTripChoose),
                  onPressed: () => choose(planned),
                ),
              ),
            ),
        ],
        const SizedBox(height: 12),
        Row(
          children: [
            if (plan.earlier case final earlier? when _ahead(earlier.datetime))
              TextButton.icon(
                icon: const Icon(Icons.keyboard_arrow_up),
                label: Text(context.l10n.earlier),
                onPressed: () => onPage(earlier),
              ),
            const Spacer(),
            if (plan.later != null)
              TextButton.icon(
                icon: const Icon(Icons.keyboard_arrow_down),
                label: Text(context.l10n.later),
                onPressed: () => onPage(plan.later!),
              ),
          ],
        ),
      ],
    );
  }
}
