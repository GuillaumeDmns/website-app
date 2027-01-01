import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:latlong2/latlong.dart';

import '../../app/routes.dart';
import '../go/go_controller.dart';
import '../go/widgets/go_top_bar.dart';
import '../../core/api/api_providers.dart';
import '../../core/api/models.dart';
import '../../core/location/location_providers.dart';
import '../../core/utils/disruption_title.dart';
import '../../core/utils/geo.dart';
import '../../core/utils/paris_time.dart';
import '../../core/utils/refresh.dart';
import '../../core/utils/time_format.dart';
import '../../core/widgets/line_badge.dart';
import '../../core/widgets/ui.dart';
import '../../l10n/l10n.dart';
import '../bikes/bike_widgets.dart';
import '../favorites/favorite_star.dart';
import '../favorites/favorites_controller.dart';
import '../journey/journey_labels.dart';
import '../journey/journey_preferences.dart';
import '../journey/journey_providers.dart';
import '../journey/journey_request.dart';
import '../journey/journey_retime.dart';
import '../journey/widgets/journey_card.dart';
import '../traffic/traffic_providers.dart';
import 'daily_trips.dart';
import '../../app/theme.dart';
import '../traffic/disruption_widgets.dart';

typedef RideSpanKey = ({String lineId, String from, String to});

/// First and last rides of a line between two stops tonight (GTFS, no real-time call), refreshed every 15 min while
/// shown: the service day changes at night
final rideSpanProvider = FutureProvider.autoDispose.family<RideSpan, RideSpanKey>((ref, key) async {
  ref.refreshEvery(const Duration(minutes: 15));
  return ref.mobilityApi.lineRideSpan(key.lineId, from: key.from, to: key.to);
});

/// Spans of the rides of a trip for [lastTripAlert], from a widget (watched)
RideSpan? Function(JourneySection ride) watchSpans(WidgetRef ref) => (ride) {
      final lineId = ride.line?.id;
      final from = ride.from?.stopAreaId;
      final to = ride.to?.stopAreaId;
      if (lineId == null || lineId.isEmpty || from == null || to == null) {
        return null;
      }
      return ref.watch(rideSpanProvider((lineId: lineId, from: from, to: to))).value;
    };

/// A last ride this close is announced
const lastRideWarning = Duration(minutes: 60);

/// `métro`, `RER`, `train`, `tram`, `bus`
String modeNoun(TransportMode mode) => switch (mode) {
      TransportMode.metro => currentL10n.modeNounMetro,
      TransportMode.rer => 'RER',
      TransportMode.transilien || TransportMode.ter => currentL10n.modeNounTrain,
      TransportMode.tram => currentL10n.modeNounTram,
      TransportMode.bus || TransportMode.noctilien => currentL10n.modeNounBus,
    };

/// `Dernier métro 1 à 00:41 · partir avant 00:33`, `Service terminé · reprise vers 05:24`; null when there is
/// nothing to say yet (the last ride more than an hour ahead)
String? lastTripText(LastTripAlert? alert, DateTime now) {
  if (alert == null) {
    return null;
  }
  if (alert.over) {
    return [currentL10n.lastRideOver, if (alert.resumesAt case final at?) currentL10n.lastRideResumes(formatClock(at))].join(' · ');
  }
  if (alert.leaveBy!.difference(now) > lastRideWarning) {
    return null;
  }
  final line = alert.ride.line;
  return [
    if (line != null && alert.lastDeparture != null)
      currentL10n.lastRideOf(modeNoun(line.mode), line.name ?? '', formatClock(alert.lastDeparture!)),
    currentL10n.lastRideLeaveBefore(formatClock(alert.leaveBy!)),
  ].join(' · ');
}

/// "Maison" or "Travail" when [point] is one of them, else its name
/// The saved trip to [place]: one ending there, else the way back of one starting there; null without
DailyTrip? tripTo(List<DailyTrip> trips, Favorite place) {
  final lat = place.lat;
  final lon = place.lon;
  if (lat == null || lon == null) {
    return null;
  }
  bool near(JourneyPoint? point) => point != null && metersBetween(LatLng(point.lat, point.lon), LatLng(lat, lon)) < 200;
  for (final trip in trips) {
    if (near(trip.end) && !near(trip.start)) {
      return trip;
    }
  }
  for (final trip in trips) {
    if (near(trip.start) && !near(trip.end)) {
      return trip.reversed();
    }
  }
  return null;
}

/// Goes to [place]: a search from where the user is, whatever trip is saved to it (that one starts from another saved
/// place, not from here, and has its own card on the home page); the start is changed on the search page
void goToPlace(BuildContext context, WidgetRef ref, Favorite place) {
  context.push(Routes.journey(ref.read(journeyPreferencesProvider).apply(JourneyRequest(
        from: const JourneyPlace.currentLocation(),
        to: favoritePlace(place),
      ))));
}

String tripPlaceName(JourneyPoint? point, List<Favorite> favorites) {
  if (point == null) {
    return '';
  }
  for (final favorite in favorites) {
    if ((favorite.kind == FavoriteKind.home || favorite.kind == FavoriteKind.work) && favorite.lat != null && favorite.lon != null &&
        metersBetween(LatLng(point.lat, point.lon), LatLng(favorite.lat!, favorite.lon!)) < 200) {
      return favorite.kind == FavoriteKind.home ? currentL10n.home : currentL10n.work;
    }
  }
  return point.name;
}

/// Whether [point] is the saved home
bool _isHome(JourneyPoint? point, List<Favorite> favorites) => tripPlaceName(point, favorites) == currentL10n.home;

/// Closer than this to a trip's start, the user is there: its next departure is within reach
const tripReach = 300.0;

/// Whether [user] is within [tripReach] of [point]
bool _near(LatLng? user, JourneyPoint? point) =>
    user != null && point != null && metersBetween(user, LatLng(point.lat, point.lon)) <= tripReach;

/// Whether [trip] is shown the way back first (audit H1): the way that leaves from where the user is ([user] at its
/// start: as saved; at its end: the way back); elsewhere or unknown, by the time: a trip from home the way back in the
/// afternoon, one to home in the morning
bool startsReversed(DailyTrip trip, List<Favorite> favorites, DateTime now, {LatLng? user}) {
  if (_near(user, trip.start)) {
    return false;
  }
  if (_near(user, trip.end)) {
    return true;
  }
  final afternoon = parisTime(now).hour >= 14;
  return (afternoon && _isHome(trip.start, favorites)) || (!afternoon && _isHome(trip.end, favorites));
}

/// Whether the user ([user]) can make [trip]'s next departure: they are at its start. Elsewhere or unknown, its time
/// is said, never "Dans 3 min" for a departure out of reach (audit H1)
bool withinReach(DailyTrip trip, LatLng? user) => _near(user, trip.start);

/// The place the user likely heads to now and the daily trip there, both or none: computed with the clock (every
/// 15 s) and the position, its readers told only when it changes
final commuteProvider = Provider.autoDispose<({Favorite place, DailyTrip trip})?>((ref) {
  final place = suggestedPlace(ref, ref.watch(nowProvider).value ?? DateTime.now());
  final trip = place == null ? null : tripTo(ref.watch(dailyTripsProvider).value ?? const [], place);
  return place == null || trip == null ? null : (place: place, trip: trip);
});

/// The place the user likely heads to now: home in the evening, work in the morning (when saved, and away from it)
Favorite? suggestedPlace(Ref ref, DateTime now) {
  final hour = parisTime(now).hour;
  final kind = hour >= 16 || hour < 3
      ? FavoriteKind.home
      : hour >= 5 && hour < 11
          ? FavoriteKind.work
          : null;
  final favorites = ref.watch(favoritesProvider).value ?? const <Favorite>[];
  final place = kind == null ? null : favorites.where((favorite) => favorite.kind == kind).firstOrNull;
  final user = ref.watch(userLocationProvider).value;
  if (place == null || place.lat == null || (user != null && metersBetween(user, LatLng(place.lat!, place.lon!)) < 300)) {
    return null;
  }
  return place;
}

/// The trips' block of the home page: first the trip the user likely makes now ("Rentrer à la maison", the suggestion
/// and the trip being one card, [commuteProvider]), then the others under "Mes trajets"; with home and work saved but no
/// trip between them, an invitation to choose that one first
class DailyTripsSection extends ConsumerWidget {
  const DailyTripsSection({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final all = ref.watch(dailyTripsProvider).value ?? const <DailyTrip>[];
    final commute = ref.watch(commuteProvider);
    final trips = [for (final trip in all) if (trip.id != commute?.trip.id) trip];
    final favorites = ref.watch(favoritesProvider).value ?? const <Favorite>[];
    final home = favorites.where((favorite) => favorite.kind == FavoriteKind.home).firstOrNull;
    final work = favorites.where((favorite) => favorite.kind == FavoriteKind.work).firstOrNull;
    final names = [for (final trip in all) {tripPlaceName(trip.start, favorites), tripPlaceName(trip.end, favorites)}];
    final commuteSaved = names.any((pair) => pair.contains(context.l10n.home) && pair.contains(context.l10n.work));

    final invite = home != null && work != null && !commuteSaved;
    final preferences = ref.watch(journeyPreferencesProvider);
    // Opened to choose the trip: "Choisir ce trajet" on each option (audit H2)
    void search(JourneyRequest request) => context.push(Routes.journey(preferences.apply(request), save: true));
    void add() => search(const JourneyRequest(from: JourneyPlace.currentLocation()));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (commute case (:final place, :final trip))
          Padding(
            padding: const EdgeInsets.only(top: 12, bottom: 2),
            child: DailyTripCard(
              key: ValueKey('commute-${trip.id}-${place.kind}'),
              trip: trip,
              heading: place.kind == FavoriteKind.home
                  ? (icon: Icons.home_rounded, title: context.l10n.homeSuggestHome)
                  : (icon: Icons.work_rounded, title: context.l10n.homeSuggestWork),
            ),
          ),
        // Without any other trip, the invitation alone: no title over a single line
        if (trips.isNotEmpty)
          SectionTitle(
            context.l10n.dailyTripsTitle,
            trailing: all.length < DailyTrips.max && !invite
                ? IconButton(
                    tooltip: context.l10n.dailyTripAdd,
                    visualDensity: VisualDensity.compact,
                    icon: const Icon(Icons.add, size: 20),
                    onPressed: add,
                  )
                : null,
            padding: const EdgeInsets.fromLTRB(4, 10, 0, 4),
          )
        else if (commute == null)
          const SizedBox(height: 12),
        for (final trip in trips)
          Padding(padding: const EdgeInsets.only(bottom: 10), child: DailyTripCard(key: ValueKey(trip.id), trip: trip)),
        // Home and work saved without a trip between them: that one first; else, without any trip, any
        if (invite)
          _AddTripLine(
            text: context.l10n.dailyTripSaveCommute(context.l10n.home, context.l10n.work),
            onTap: () => search(JourneyRequest(from: favoritePlace(home), to: favoritePlace(work))),
          )
        else if (all.isEmpty)
          _AddTripLine(text: context.l10n.dailyTripAdd, hint: context.l10n.dailyTripAddHint, onTap: add),
      ],
    );
  }
}

/// An invitation to save a trip, on one dashed line (nothing saved yet): "Enregistrer le trajet Maison → Travail",
/// or "Ajouter un trajet" with what it gives ([hint]). It opens the journey search, where an option is chosen and
/// saved from its detail.
class _AddTripLine extends StatelessWidget {
  const _AddTripLine({required this.text, this.hint, required this.onTap});

  final String text;
  final String? hint;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final radius = BorderRadius.circular(AppTheme.radius);
    return CustomPaint(
      foregroundPainter: _DashedBorder(color: context.colors.controlOutline, radius: AppTheme.radius),
      child: Material(
        color: Colors.transparent,
        borderRadius: radius,
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 12, 8, 12),
            child: Row(
              children: [
                Icon(Icons.route, size: 20, color: theme.colorScheme.primary),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(text, style: theme.textTheme.bodyMedium?.copyWith(fontSize: 15, fontWeight: FontWeight.w500)),
                      if (hint case final hint?)
                        Text(hint, style: theme.textTheme.bodySmall?.copyWith(color: context.colors.muted)),
                    ],
                  ),
                ),
                Icon(Icons.chevron_right, color: theme.colorScheme.onSurfaceVariant),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// A dashed rounded outline
class _DashedBorder extends CustomPainter {
  const _DashedBorder({required this.color, required this.radius});

  final Color color;
  final double radius;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1;
    final outline = ui.Path()..addRRect(RRect.fromRectAndRadius((Offset.zero & size).deflate(0.5), Radius.circular(radius)));
    for (final metric in outline.computeMetrics()) {
      for (var start = 0.0; start < metric.length; start += 8) {
        canvas.drawPath(metric.extractPath(start, start + 4), paint);
      }
    }
  }

  @override
  bool shouldRepaint(_DashedBorder oldDelegate) => oldDelegate.color != color || oldDelegate.radius != radius;
}

/// A daily trip: when to leave for its next departures (large, green) and when it arrives, from the departures of its
/// lines, GO in one tap, its lines, then what threatens it: a disrupted line, the last metro of the night (an hour
/// ahead it becomes the main information: "Partez avant 00:33")
class DailyTripCard extends ConsumerStatefulWidget {
  const DailyTripCard({super.key, required this.trip, this.heading});

  /// As given when [heading] is set (already the way to the suggested place), else turned by [startsReversed]
  final DailyTrip trip;

  /// The home page's suggestion this card answers ("Aller au travail" and its icon), instead of the trip's name
  final ({IconData icon, String title})? heading;

  @override
  ConsumerState<DailyTripCard> createState() => _DailyTripCardState();
}

class _DailyTripCardState extends ConsumerState<DailyTripCard> {
  /// The way the user turned it to ("Trajet retour"); null: the way that leaves from where they are ([startsReversed])
  bool? _turned;

  late DailyTrip _back = widget.trip.reversed();

  @override
  void didUpdateWidget(DailyTripCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.trip != widget.trip) {
      _back = widget.trip.reversed();
    }
  }

  /// GO on [journey], the trip as the card shows it: opened as it is when it follows this trip already, asking first
  /// when it follows another one (as a journey's detail does)
  Future<void> _go(JourneyOption journey, JourneyRequest request) async {
    final followed = ref.read(goControllerProvider)?.journey;
    if (followed == null || !sameTrip(followed, journey)) {
      if (followed != null && !await confirmGoReplace(context) || !mounted) {
        return;
      }
      ref.read(goControllerProvider.notifier).start(journey, request);
    }
    context.push(Routes.go);
  }

  Future<void> _remove() => removeSavedTrip(context, ref, widget.trip);

  /// The departures of [journey]'s first ride, as [upcomingTrips] asks them: why it has none to give
  AsyncValue<List<Ride>>? _firstDepartures(JourneyOption journey, DateTime now) {
    final plan = retimeJourney(journey, lookup: (_) => null, now: now).rides.values.firstOrNull;
    return plan == null ? null : ref.watch(rideOptionsProvider(plan.key));
  }

  @override
  Widget build(BuildContext context) {
    final favorites = ref.watch(favoritesProvider).value ?? const <Favorite>[];
    final now = ref.watch(nowProvider).value ?? DateTime.now();
    final user = ref.watch(userLocationProvider).value;
    // The suggestion's card is the way to its place already
    final reversed = _turned ?? (widget.heading == null && startsReversed(widget.trip, favorites, now, user: user));
    final trip = reversed ? _back : widget.trip;
    final reach = withinReach(trip, user);
    final options = upcomingTrips(trip.journey, lookup: watchRides(ref, now), now: now);
    // Without a known departure, no time is shown: the trip's own only give its lines and its duration
    final known = options.isNotEmpty;
    final next = options.firstOrNull ?? trip.journey;
    final departures = known ? null : _firstDepartures(trip.journey, now);
    void openDetail() {
      final journey = known ? next : retimeJourney(trip.journey, lookup: (_) => null, now: now).journey;
      ref.read(selectedJourneyProvider.notifier).select(journey, trip.request);
      context.push(Routes.journeyDetailOf(trip.request, journey));
    }

    final last = lastTripAlert(trip.journey, watchSpans(ref), now);
    // The last ride close: when to leave at the latest is what matters now
    final leaveBy = last?.leaveBy;
    final night = leaveBy != null && leaveBy.difference(now) <= lastRideWarning;
    final alert = night ? null : lastTripText(last, now);
    final theme = Theme.of(context);
    final colors = context.colors;
    final leaveIn = next.departure.difference(now);
    final startName = tripPlaceName(trip.start, favorites);
    final endName = tripPlaceName(trip.end, favorites);
    final name = context.l10n.dailyTripName(startName, endName);
    final icon = endName == context.l10n.home
        ? Icons.home_rounded
        : endName == context.l10n.work
        ? Icons.work_rounded
        : Icons.route;
    // A disrupted line of the trip, with what happens on it
    final traffic = {for (final line in ref.watch(trafficProvider).value ?? const <LineTraffic>[]) line.line.id: line};
    final disrupted = next.rides
        .map((ride) => traffic[ride.line?.id])
        .where((line) => line?.severity != null && line!.severity != DisruptionSeverity.info)
        .firstOrNull;
    final large = theme.textTheme.headlineSmall?.copyWith(fontSize: 22, height: 1.2);
    final heading = widget.heading;

    return AppCard(
      padding: const EdgeInsets.fromLTRB(16, 4, 4, 14),
      onTap: openDetail,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              if (heading != null)
                Icon(heading.icon, size: 18, color: heading.icon == Icons.work_rounded ? theme.colorScheme.secondary : theme.colorScheme.primary)
              else
                IconBubble(icon, color: theme.colorScheme.primary, size: 28),
              SizedBox(width: heading != null ? 8 : 10),
              Expanded(
                child: Text(heading?.title ?? name, maxLines: 1, overflow: TextOverflow.ellipsis, style: theme.textTheme.titleSmall?.copyWith(fontSize: 14)),
              ),
              IconButton(
                tooltip: context.l10n.dailyTripReverse,
                visualDensity: VisualDensity.compact,
                icon: Icon(Icons.swap_horiz, size: 20, color: colors.muted),
                onPressed: () => setState(() => _turned = !reversed),
              ),
              PopupMenuButton<void>(
                tooltip: context.l10n.dailyTripMenu,
                icon: Icon(Icons.more_vert, size: 20, color: colors.muted),
                itemBuilder: (context) => [
                  PopupMenuItem(onTap: _remove, child: Text(context.l10n.favoriteRemove)),
                ],
              ),
            ],
          ),
          Padding(
            padding: const EdgeInsets.only(right: 12),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (night)
                        Row(
                          children: [
                            Icon(Icons.nightlight_round, size: 20, color: colors.warning),
                            const SizedBox(width: 6),
                            Flexible(child: Text(context.l10n.leaveBefore(formatClock(leaveBy)), style: large?.copyWith(color: colors.warning))),
                          ],
                        )
                      else if (!known)
                        if (departures?.hasValue ?? true)
                          Text(context.l10n.widgetNoDeparture, style: theme.textTheme.bodyMedium?.copyWith(color: colors.muted))
                        else if (departures!.hasError)
                          Text(context.l10n.dailyTripNoTimes, style: theme.textTheme.bodyMedium?.copyWith(color: colors.muted))
                        else
                          // Its place while the departures load
                          _Loading(width: 110, style: large)
                      else if (reach)
                        Text(
                          switch (leaveIn.inMinutes) {
                            <= 0 => context.l10n.leaveNowShort,
                            final minutes when minutes < 60 => context.l10n.leaveInMinutes(minutes),
                            _ => leaveInLabel(leaveIn),
                          },
                          style: large?.copyWith(color: colors.live),
                        )
                      else
                        // Not where it starts: its time, never "Dans 3 min" for a departure out of reach
                        Text(context.l10n.departureAtTime(formatClock(next.departure)), style: large),
                      if (known || night) ...[
                        const SizedBox(height: 2),
                        Text(
                          night
                              ? [
                                  context.l10n.goArrivesIn(formatDuration(leaveBy.difference(now).inSeconds)),
                                  if (last!.ride.line case final line? when last.lastDeparture != null)
                                    context.l10n.lastRideOf(modeNoun(line.mode), line.name ?? '', formatClock(last.lastDeparture!)),
                                ].join(' · ')
                              : reach
                              ? '${formatClock(next.departure)} → ${formatClock(next.arrival)}'
                              : context.l10n.dailyTripFrom(startName, formatClock(next.arrival)),
                          style: theme.textTheme.bodySmall,
                        ),
                      ],
                    ],
                  ),
                ),
                const SizedBox(width: 12),
                // At night, when to leave takes the room
                if (night)
                  const SizedBox.shrink()
                else if (next.duration < 3600)
                  Text.rich(TextSpan(children: [
                    TextSpan(text: '${(next.duration / 60).round()}', style: large),
                    TextSpan(text: '\u00a0min', style: theme.textTheme.labelMedium),
                  ]))
                else
                  Text(formatDuration(next.duration), style: large),
                const SizedBox(width: 12),
                // Straight to GO on the next departure: the usual gesture for a daily trip; its detail without one
                FilledButton(
                  style: FilledButton.styleFrom(minimumSize: const Size(60, 44), padding: const EdgeInsets.symmetric(horizontal: 18)),
                  onPressed: !known ? openDetail : () {
                    HapticFeedback.mediumImpact();
                    _go(next, trip.request);
                  },
                  child: Text(context.l10n.go),
                ),
              ],
            ),
          ),
          Padding(padding: const EdgeInsets.only(top: 10, right: 12), child: SectionsStrip(journey: next)),
          if (known)
            Padding(padding: const EdgeInsets.only(top: 10, right: 12), child: _StationDepartures(options: options))
          else if (departures?.isLoading ?? false)
            Padding(padding: const EdgeInsets.only(top: 10), child: _Loading(width: 180, style: theme.textTheme.bodyMedium)),
          if (disrupted != null)
            Padding(
              padding: const EdgeInsets.only(top: 10, right: 12),
              child: NoticeLine(
                icon: disrupted.works ? worksIcon : severityIcon(disrupted.severity),
                color: trafficColor(context, disrupted.severity, works: disrupted.works),
                text: switch (disrupted.titles.firstOrNull) {
                  // Titles often name the line already, in their own words (`Ligne L : …` for the Transilien L)
                  final title? when title.contains(disrupted.line.label) || titleBeside(disrupted.line, title) != title => title,
                  final title => context.l10n.lineTrafficNotice(
                      disrupted.line.label,
                      title ?? trafficLabel(disrupted.severity, works: disrupted.works),
                    ),
                },
              ),
            ),
          if (alert != null)
            Padding(
              padding: const EdgeInsets.only(top: 10, right: 12),
              child: NoticeLine(icon: last?.over == true ? Icons.bedtime_outlined : Icons.nightlight_round, text: alert),
            ),
        ],
      ),
    );
  }
}

/// Holds the place of a text of [style] while it loads
class _Loading extends StatelessWidget {
  const _Loading({required this.width, required this.style});

  final double width;
  final TextStyle? style;

  @override
  Widget build(BuildContext context) => Container(
        width: width,
        decoration: BoxDecoration(color: context.colors.subtle, borderRadius: BorderRadius.circular(6)),
        child: ExcludeSemantics(child: Text('', style: style)),
      );
}

/// The times at the station: when the trip's first ride leaves its stop, for the next departures of the trip. What
/// a regular needs to know when to leave home, without doing the sum from "leave in".
class _StationDepartures extends StatelessWidget {
  const _StationDepartures({required this.options});

  /// The trip on its next departures ([upcomingTrips])
  final List<JourneyOption> options;

  @override
  Widget build(BuildContext context) {
    final rides = [for (final option in options) ?option.rides.firstOrNull];
    final first = rides.firstOrNull;
    final from = first?.from;
    if (first == null || from == null) {
      // A Vélib trip: the bikes at the station it takes one from
      if (options.firstOrNull?.sections.where(isBikeShare).firstOrNull case final bike?) {
        return _BikeStart(section: bike);
      }
      return const SizedBox.shrink();
    }
    final theme = Theme.of(context);
    final stop = stopName(from.name);
    final times = [for (final ride in rides) formatClock(ride.departure)];
    final station = [
      if (first.line case final line?) ...[LineBadge(line, size: 20), const SizedBox(width: 8)],
      Flexible(child: Text(stop, maxLines: 1, overflow: TextOverflow.ellipsis, style: theme.textTheme.bodySmall)),
    ];
    Widget departures({required int maxLines}) => Text.rich(
          TextSpan(
            children: [
              TextSpan(text: times.first, style: TextStyle(fontWeight: FontWeight.w600, color: theme.colorScheme.onSurface)),
              if (times.length > 1) TextSpan(text: '\u00a0· ${times.skip(1).join('\u00a0· ')}'),
            ],
          ),
          maxLines: maxLines,
          style: theme.textTheme.bodyMedium?.copyWith(fontSize: 14, letterSpacing: 0, color: context.colors.muted),
        );
    return Semantics(
      label: context.l10n.dailyTripAtStop(stop, times.join(', ')),
      excludeSemantics: true,
      // The times under the stop with a large text: they ran out of the card on a small phone
      child: MediaQuery.textScalerOf(context).scale(1) >= 1.3
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [Row(children: station), const SizedBox(height: 2), departures(maxLines: 2)],
            )
          : Row(children: [...station, const SizedBox(width: 10), departures(maxLines: 1)]),
    );
  }
}

/// The star of the journey shown: saves it as a daily trip, or takes it out of them, as every favorite (Q4)
class SaveDailyTripButton extends StatelessWidget {
  const SaveDailyTripButton({super.key, required this.journey, required this.request});

  final JourneyOption journey;
  final JourneyRequest? request;

  @override
  Widget build(BuildContext context) {
    // Without public transport nor Vélib (a walk), nothing to keep: the way is the same at any time
    if (journey.rides.isEmpty && !journey.sections.any(isBikeShare)) {
      return const SizedBox.shrink();
    }
    return FavoriteStar(target: TripTarget(journey, request));
  }
}

/// On a ride of a journey: its line's last departure of the night when the ride is among the last ones
class LastRideTag extends ConsumerWidget {
  const LastRideTag({super.key, required this.ride});

  final JourneySection ride;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final span = watchSpans(ref)(ride);
    final last = span?.last;
    final line = ride.line;
    if (last == null || line == null) {
      return const SizedBox.shrink();
    }
    final next = span!.next;
    final allNight = next != null && next.departure.difference(last.departure) < const Duration(hours: 1);
    // Taken within the half hour before the last one
    if (allNight || last.departure.difference(ride.departure) > const Duration(minutes: 30) ||
        last.departure.isBefore(ride.departure.subtract(const Duration(minutes: 1)))) {
      return const SizedBox.shrink();
    }
    return PillTag(
      icon: Icons.nightlight_round,
      text: context.l10n.lastRideOf(modeNoun(line.mode), line.name ?? '', formatClock(last.departure)),
      color: context.colors.warning,
    );
  }
}

/// A Vélib trip's start on its card: the station a bike is taken from and the bikes there now (the open data's
/// counts, no quota)
class _BikeStart extends ConsumerWidget {
  const _BikeStart({required this.section});

  final JourneySection section;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final from = section.from;
    if (from == null) {
      return const SizedBox.shrink();
    }
    final theme = Theme.of(context);
    final station = ref.watch(nearbyBikesProvider((lat: from.lat, lon: from.lon, radius: 60, limit: 1))).value?.firstOrNull;
    return Row(
      children: [
        Icon(Icons.pedal_bike, size: 18, color: context.colors.bike),
        const SizedBox(width: 8),
        Flexible(
          child: Text(
            station?.name ?? from.name.replaceFirst('Station Vélib ', ''),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.bodySmall,
          ),
        ),
        if (station != null) ...[const SizedBox(width: 10), BikeCounts(station: station, docks: false)],
      ],
    );
  }
}

