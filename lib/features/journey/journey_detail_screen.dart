import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../app/routes.dart';
import '../../app/shell.dart';
import '../../app/theme.dart';
import '../../core/api/models.dart';
import '../../core/location/location_providers.dart';
import '../../core/map/map_overlay.dart';
import '../../core/platform/share.dart';
import '../../core/utils/colors.dart';
import '../../core/utils/time_format.dart';
import '../../l10n/l10n.dart';
import '../daily_trips/daily_trip_widgets.dart';
import '../go/go_controller.dart';
import '../go/go_tracker.dart';
import 'journey_labels.dart';
import 'journey_providers.dart';
import 'journey_request.dart';
import 'journey_retime.dart';
import 'station_accesses.dart';
import 'widgets/journey_map.dart';
import 'widgets/journey_sections.dart';
import 'widgets/journey_timeline.dart';
import 'widgets/ride_alerts.dart';

/// Step by step view of a journey option. Each ride lists its departures; choosing another one moves the journey
/// to it, the following connections included (see [retimeJourney]).
class JourneyDetailScreen extends ConsumerStatefulWidget {
  const JourneyDetailScreen({super.key, this.query = ''});

  /// Search, departure time and lines of the option (`Routes.journeyDetailOf`): the option is found again from them
  /// when it is not in memory (web reload, shared link)
  final String query;

  @override
  ConsumerState<JourneyDetailScreen> createState() => _JourneyDetailScreenState();
}

class _JourneyDetailScreenState extends ConsumerState<JourneyDetailScreen> {
  /// Departures chosen by section index, for [_choicesOf]
  Map<int, Ride> _choices = const {};
  JourneyOption? _choicesOf;

  /// Ride whose stops are shown in the timeline, framed on the map; null: the whole journey
  int? _focused;

  void _focus(int index, bool focus) => setState(() => _focused = focus ? index : (_focused == index ? null : _focused));

  void _choose(int index, Ride ride) => setState(() {
    // The following rides go back to the first departure they can catch
    _choices = {
      for (final entry in _choices.entries)
        if (entry.key < index) entry.key: entry.value,
      index: ride,
    };
  });

  @override
  Widget build(BuildContext context) {
    final params = Uri.splitQueryString(widget.query);
    final departure = DateTime.tryParse(params['dep'] ?? '');
    final selected = ref.watch(selectedJourneyProvider);
    // The option in memory when it is the one of the URL
    final inMemory = selected != null && (departure == null || selected.departure.isAtSameMomentAs(departure));
    final shared = inMemory || departure == null ? null : ref.watch(sharedJourneyProvider(widget.query));
    final planned = inMemory ? selected : shared?.value;
    final request = inMemory ? ref.read(selectedJourneyProvider.notifier).request : JourneyRequest.fromQuery(params);

    void back() =>
        context.canPop() ? context.pop() : context.go(request == null ? Routes.home : Routes.journey(request));

    if (planned == null) {
      // A list, for the bottom sheet to move with
      return ListView(
        controller: PanelScrollScope.of(context),
        children: [
          Align(
            alignment: Alignment.centerLeft,
            child: IconButton(tooltip: context.l10n.back, icon: const Icon(Icons.arrow_back), onPressed: back),
          ),
          if (shared != null && shared.isLoading)
            const Padding(
              padding: EdgeInsets.all(24),
              child: Center(child: CircularProgressIndicator()),
            )
          else
            Padding(
              padding: const EdgeInsets.all(24),
              child: Column(
                children: [
                  Text(context.l10n.journeyNotFound, textAlign: TextAlign.center),
                  if (request != null && request.isComplete)
                    TextButton(
                      onPressed: () => context.go(Routes.journey(request.copyWith(datetime: () => null))),
                      child: Text(context.l10n.searchAgain),
                    ),
                ],
              ),
            ),
        ],
      );
    }

    if (_choicesOf != planned) {
      _choicesOf = planned;
      _choices = const {};
      _focused = null;
    }
    final now = ref.watch(nowProvider).value ?? DateTime.now();
    // GO follows this trip (started from here, or another departure of it): the detail shows the departures GO
    // follows, and a departure chosen here is chosen in GO; its button takes GO up again rather than starting it over
    // (only what it needs of GO's state: not rebuilt at each fix)
    final go = ref.watch(goControllerProvider.select((state) => state == null
        ? null
        : (journey: state.journey, tracker: state.tracker, step: state.progress.step, onBoard: state.progress.phase == GoPhase.onBoard)));
    final followed = go != null && sameTrip(go.journey, planned) ? go : null;
    final RetimedJourney retimed;
    if (followed == null) {
      retimed = retimeJourney(planned, lookup: watchRides(ref, now), now: now, choices: _choices);
    } else {
      // Its rides from the one GO waits for on: the one on board, and those before, as GO has them
      final steps = followed.tracker.steps;
      final step = followed.step + (followed.onBoard ? 1 : 0);
      final from = step < steps.length ? steps[step].sectionIndex : followed.journey.sections.length;
      final sections = followed.journey.sections;
      retimed = retimeJourney(followed.journey, lookup: watchRides(ref, now), now: now, from: from, choices: {
        // GO's own departures, kept (found again in the lists for their real time), not the first ones catchable
        for (var index = from; index < sections.length; index++)
          if (sections[index].kind == SectionKind.transit)
            index: Ride(
              departure: Departure(time: sections[index].departure, realtime: false),
              destination: sections[index].headsign ?? '',
              arrivalAt: sections[index].arrival,
            ),
      });
    }
    final journey = retimed.journey;
    void choose(int index, Ride ride) {
      if (followed == null) {
        _choose(index, ride);
        return;
      }
      final step = followed.tracker.steps.indexWhere((step) => step.sectionIndex == index);
      if (step >= 0) {
        ref.read(goControllerProvider.notifier).choose(step, ride, byUser: true);
      }
    }

    return MapOverlayScope(
      overlay: journeyOverlay(
        context,
        journey,
        fitSection: _focused,
        stations: journeyStationAccesses(journey, watchStationEntrances(ref, journey)),
      ),
      // Citymapper's big green GO stays at hand at the bottom, whatever is scrolled
      child: Column(
        children: [
          Expanded(child: _content(context, journey, retimed, planned, request, back, now, choose)),
          _GoFooter(
            resume: followed != null,
            onGo: () async {
              if (followed == null) {
                // GO follows another trip: replaced only once the user says so
                if (go != null && !await _confirmReplace(context)) {
                  return;
                }
                ref.read(goControllerProvider.notifier).start(journey, request);
              }
              if (context.mounted) {
                context.push(Routes.go);
              }
            },
          ),
        ],
      ),
    );
  }

  Widget _content(BuildContext context, JourneyOption journey, RetimedJourney retimed, JourneyOption planned, JourneyRequest? request,
      VoidCallback back, DateTime now, void Function(int index, Ride ride) choose) {
    final theme = Theme.of(context);
    final durationStyle = theme.textTheme.titleLarge?.copyWith(fontFeatures: const [FontFeature.tabularFigures()]);
    final arrivalStyle = TextStyle(fontSize: 15, fontWeight: FontWeight.w500, letterSpacing: 0, color: context.colors.muted);
    final arrival = context.l10n.arrivalAt(formatClock(journey.arrival));
    return ListView(
        controller: PanelScrollScope.of(context),
        padding: const EdgeInsets.fromLTRB(4, 0, 16, 24),
        children: [
          // The essentials with the back button, each said once: the duration and the arrival, then when to leave
          // (the timeline has the times), the transfers and the fare; saving and sharing
          Row(
            children: [
              IconButton(tooltip: context.l10n.back, icon: const Icon(Icons.arrow_back), onPressed: back),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // With a large text the arrival under the duration, made smaller rather than cut ("arrivée 22:4 / 3")
                    if (MediaQuery.textScalerOf(context).scale(1) >= 1.3) ...[
                      Semantics(header: true, child: Text(formatDuration(journey.duration), style: durationStyle)),
                      FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(arrival, maxLines: 1, softWrap: false, style: durationStyle?.merge(arrivalStyle)),
                      ),
                    ] else
                      Semantics(
                        header: true,
                        child: Text.rich(
                          TextSpan(children: [
                            TextSpan(text: formatDuration(journey.duration)),
                            TextSpan(text: '\u00a0· $arrival', style: arrivalStyle),
                          ]),
                          style: durationStyle,
                        ),
                      ),
                    Text.rich(
                      TextSpan(children: [
                        TextSpan(
                          text: leaveLabel(journey.departure, now, timed: journey.rides.isNotEmpty),
                          style: TextStyle(
                            fontWeight: FontWeight.w600,
                            color: departureGone(journey.departure, now, timed: journey.rides.isNotEmpty)
                                ? context.colors.muted
                                : journey.rides.firstOrNull?.realtime == true
                                ? context.colors.live
                                : theme.colorScheme.onSurface,
                          ),
                        ),
                        // On one line on a phone; a larger text breaks after a dot, not before
                        if (journey.transfers > 0) TextSpan(text: '\u00a0· ${context.l10n.transfersShort(journey.transfers).replaceAll(' ', '\u00a0')}'),
                        if (journey.fare != null && journey.fare! > 0) TextSpan(text: '\u00a0· ${formatFare(journey.fare!).replaceAll(' ', '\u00a0')}'),
                      ]),
                      style: theme.textTheme.bodySmall?.copyWith(letterSpacing: 0),
                    ),
                  ],
                ),
              ),
              SaveDailyTripButton(journey: planned, request: request),
              IconButton(
                tooltip: context.l10n.share,
                icon: const Icon(Icons.ios_share),
                onPressed: () => shareLink(
                  context,
                  title: context.l10n.journeyShareTitle(
                    journey.sections.firstOrNull?.from?.name ?? '',
                    journey.sections.lastOrNull?.to?.name ?? '',
                  ),
                  location: Routes.journeyDetailOf((request ?? const JourneyRequest()).forSharing(planned), planned),
                ),
              ),
            ],
          ),
          // In a wheelchair, whether the way can be made, before anything else
          if (request != null && request.wheelchair) _AccessibilityVerdict(journey: journey, request: request),
          const SizedBox(height: 10),
          Padding(
            padding: const EdgeInsets.only(left: 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final (index, section) in journey.sections.indexed)
                  // A wait after a move is said on the move's line
                  if (!_waitsAfterMove(journey, index))
                    JourneySectionTile(
                      section: section,
                      isFirst: index == 0,
                      ride: retimed.rides[index],
                      waitAfter: _waitsAfterMove(journey, index + 1) ? journey.sections[index + 1].duration : null,
                      afterRide: index > 0 && journey.sections[index - 1].kind == SectionKind.transit,
                      onChoose: (ride) => choose(index, ride),
                      focused: _focused == index,
                      onFocus: (focus) => _focus(index, focus),
                    ),
                if (journey.sections.lastOrNull?.to case final end?)
                  TimelineRow(
                    color: _endColor(context, journey),
                    time: formatClock(journey.arrival),
                    dot: true,
                    isLast: true,
                    child: PlaceName(end),
                  ),
              ],
            ),
          ),
          // The transfers and the fare are in the header: only what the journey emits is left to say
          if (journey.co2 case final co2?)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 12, 0, 0),
              child: Text(context.l10n.co2(co2.round()), style: theme.textTheme.bodySmall),
            ),
        ],
    );
  }
}

/// Step-free journeys asked and an elevator out of order where [journey] gets on or off a ride: "Ce trajet n'est pas
/// accessible", where, and the first option of the same search without any (its results at hand: never a search of
/// its own). Which elevator of a station the way takes is unknown: any of them out says it.
class _AccessibilityVerdict extends ConsumerWidget {
  const _AccessibilityVerdict({required this.journey, required this.request});

  final JourneyOption journey;
  final JourneyRequest request;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final outages = watchElevatorOutages(ref, journey);
    if (outages.isEmpty) {
      return const SizedBox.shrink();
    }
    final theme = Theme.of(context);
    final color = theme.colorScheme.error;
    final plan = ref.watch(journeyPlanProvider(request).exists) ? ref.watch(journeyPlanProvider(request)).value : null;
    final other = plan == null
        ? null
        : [for (final option in byArrival(plan.journeys)) option.journey]
            .where((option) => option.rides.isNotEmpty && !sameTrip(option, journey) && watchElevatorOutages(ref, option).isEmpty)
            .firstOrNull;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 10, 0, 0),
      child: Container(
        padding: const EdgeInsets.fromLTRB(12, 10, 8, 4),
        decoration: BoxDecoration(color: color.withValues(alpha: 0.1), borderRadius: BorderRadius.circular(12)),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(Icons.not_accessible, size: 20, color: color),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(context.l10n.journeyNotAccessible, style: theme.textTheme.titleSmall?.copyWith(color: color)),
                      const SizedBox(height: 2),
                      Text(
                        context.l10n.elevatorsOutAt(outages.map((outage) => outage.stop).join(', ')),
                        style: theme.textTheme.bodySmall,
                      ),
                    ],
                  ),
                ),
              ],
            ),
            if (other != null)
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  icon: const Icon(Icons.accessible_forward, size: 18),
                  label: Text(context.l10n.otherAccessibleOption(formatClock(other.arrival))),
                  onPressed: () {
                    ref.read(selectedJourneyProvider.notifier).select(other, request);
                    context.replace(Routes.journeyDetailOf(request, other));
                  },
                ),
              )
            else
              Padding(
                padding: const EdgeInsets.fromLTRB(28, 4, 0, 8),
                child: Text(context.l10n.noOtherAccessibleOption, style: theme.textTheme.bodySmall?.copyWith(color: context.colors.muted)),
              ),
          ],
        ),
      ),
    );
  }
}

/// "Remplacer le trajet suivi ?": GO follows another trip, which starting this one ends
Future<bool> _confirmReplace(BuildContext context) async =>
    await showDialog<bool>(
      context: context,
      useRootNavigator: true,
      builder: (context) => AlertDialog(
        title: Text(context.l10n.goReplaceQuestion),
        content: Text(context.l10n.goReplaceText),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: Text(MaterialLocalizations.of(context).cancelButtonLabel)),
          TextButton(onPressed: () => Navigator.pop(context, true), child: Text(context.l10n.goReplace)),
        ],
      ),
    ) ??
    false;

/// Whether the section at [index] is a wait right after a walk, a transfer or another move (not a Vélib ride, whose
/// stations have their own rows): the move's line says it, `4 min à pied, 3 min d'attente`
bool _waitsAfterMove(JourneyOption journey, int index) {
  if (index <= 0 || index >= journey.sections.length || journey.sections[index].kind != SectionKind.wait) {
    return false;
  }
  final before = journey.sections[index - 1];
  return switch (before.kind) {
    SectionKind.walk || SectionKind.transfer || SectionKind.car || SectionKind.other => true,
    SectionKind.bike => !isBikeShare(before),
    SectionKind.transit || SectionKind.wait => false,
  };
}

/// The last ride's color, for where the journey ends (the walk's dark grey after it, red without any ride)
Color _endColor(BuildContext context, JourneyOption journey) {
  final last = journey.sections.lastOrNull;
  if (last?.kind == SectionKind.transit) {
    return parseHexColor(last?.line?.color, Theme.of(context).colorScheme.primary);
  }
  return Theme.of(context).colorScheme.onSurface;
}

/// At the bottom of the detail, whatever is scrolled: the big green GO, all the width; "Reprendre GO" while GO
/// follows this trip, which it opens as it is (another trip followed is replaced once confirmed)
class _GoFooter extends StatelessWidget {
  const _GoFooter({required this.onGo, this.resume = false});

  final VoidCallback onGo;
  final bool resume;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: theme.colorScheme.surface,
        border: Border(top: BorderSide(color: theme.colorScheme.outline, width: 0.5)),
      ),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
          child: FilledButton.icon(
            style: FilledButton.styleFrom(textStyle: theme.textTheme.titleMedium?.copyWith(fontSize: 16, letterSpacing: 0.5)),
            icon: const Icon(Icons.navigation, size: 22),
            label: Text(resume ? context.l10n.goResume : context.l10n.go),
            onPressed: () {
              HapticFeedback.mediumImpact();
              onGo();
            },
          ),
        ),
      ),
    );
  }
}
