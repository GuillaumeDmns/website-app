import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:latlong2/latlong.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/routes.dart';
import '../../app/shell.dart';
import '../../app/theme.dart';
import '../../core/api/models.dart';
import '../../core/location/location_providers.dart';
import '../../core/map/map_overlay.dart';
import '../../core/utils/geo.dart';
import '../../core/utils/time_format.dart';
import '../../core/widgets/async_view.dart';
import '../../core/widgets/line_badge.dart';
import '../../core/widgets/skeleton.dart';
import '../../core/widgets/ui.dart';
import '../../l10n/l10n.dart';
import '../home/line_paths.dart';
import '../home/map_stops.dart';
import '../lines/line_vehicles.dart';
import '../lines/vehicle_sheet.dart';
import '../stops/stop_screen.dart';
import '../stops/widgets/stop_departures_card.dart';
import '../vehicle/vehicle_ride.dart';
import 'on_board_belief.dart';
import 'on_board_search.dart';
import 'on_board_seeker.dart';

/// A station this far (m) at most may be the one the user is at: a train's platform is up to 400 m long
const _atStation = 450.0;

/// Departures of the station to choose from, not moving yet
const _departuresShown = 6;

/// "Je suis à bord" (`/on-board`, from the home page's pill): which vehicle the user is in, without a journey. The
/// vehicles they may be in narrow down as they ride; they touch theirs at any time, its page opens. Not moving yet, the
/// next departures of the station they are at.
class OnBoardScreen extends ConsumerWidget {
  const OnBoardScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final search = ref.watch(onBoardSearchProvider);
    final around = {for (final line in search.lines) line.id};
    final network = ref.watch(guidedLinePathsProvider).value ?? const <KindLine>[];

    return MapOverlayScope(
      overlay: MapOverlay(
        // The lines the user may be on, under their dot; the map goes with them
        network: [for (final line in network) if (around.contains(line.line.id)) line.line],
        follow: search.position == null ? null : MapFollow.overhead(search.position!, user: true),
      ),
      child: ListView(
        controller: PanelScrollScope.of(context),
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
        children: [
          Transform.translate(
            // The back button's own margin, so that its arrow is in line with the cards
            offset: const Offset(-12, 0),
            child: Row(
              children: [
                IconButton(
                  tooltip: context.l10n.back,
                  icon: const Icon(Icons.arrow_back),
                  // Alone (opened by its address, reloaded on the web): the home page
                  onPressed: () => context.canPop() ? context.pop() : context.go(Routes.home),
                ),
                Expanded(
                  child: Semantics(
                    header: true,
                    child: Text(context.l10n.onBoardTitle, style: theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w600)),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 4),
          ..._content(context, ref, search),
        ],
      ),
    );
  }

  List<Widget> _content(BuildContext context, WidgetRef ref, OnBoardSearch search) {
    final l10n = context.l10n;
    final issue = ref.watch(locationIssueProvider);
    if (issue != null) {
      return [
        _Message(
          title: l10n.onBoardNoPosition,
          action: (
            label: issue == LocationIssue.serviceDisabled ? l10n.locationTurnOn : l10n.locationAllow,
            icon: Icons.my_location,
            onPressed: () => fixLocationIssue(ref, issue),
          ),
        ),
      ];
    }
    return switch (search.stage) {
      OnBoardStage.locating when search.imprecise => [_Message(title: l10n.onBoardImprecise, text: l10n.onBoardImpreciseHint)],
      OnBoardStage.locating => [_Message(title: l10n.onBoardLocating), const SizedBox(height: 12), const SkeletonCards(count: 2)],
      OnBoardStage.searching => [
          _Message(title: l10n.onBoardSearching, text: l10n.onBoardSearchingHint),
          const SizedBox(height: 12),
          const SkeletonCards(count: 2),
        ],
      OnBoardStage.still => [
          _Message(title: l10n.onBoardStill, text: l10n.onBoardStillHint),
          if (search.position != null) _StationDepartures(position: search.position!),
        ],
      OnBoardStage.found => [..._found(context, ref, search), if (!search.moving && search.position != null) _StationDepartures(position: search.position!)],
      OnBoardStage.unsupported => [
          _Message(title: l10n.onBoardUnsupported, text: l10n.onBoardUnsupportedHint),
        ],
      OnBoardStage.notFound => [
          _Message(
            title: l10n.onBoardNotFound,
            text: l10n.onBoardNotFoundHint,
            action: (label: l10n.onBoardAgain, icon: Icons.refresh, onPressed: ref.read(onBoardSearchProvider.notifier).again),
          ),
          if (search.lines.isNotEmpty) ...[
            SectionTitle(l10n.onBoardLines),
            _Rows([for (final line in search.lines) _LineRow(line: line)]),
          ],
        ],
    };
  }

  List<Widget> _found(BuildContext context, WidgetRef ref, OnBoardSearch search) {
    final l10n = context.l10n;
    void choose(OnBoardGuess guess) {
      HapticFeedback.lightImpact();
      ref.read(onBoardSearchProvider.notifier).chosen(guess);
      final line = guess.way.line;
      context.push(
        guess.vehicle == null
            ? Routes.line(line.id, towards: guess.way.branch.headsign)
            : Routes.vehicle(line.id, vehicle: guess.vehicle!.id, towards: guess.vehicle!.destination, aboard: true),
        extra: line,
      );
    }

    final now = ref.watch(onBoardClockProvider)();
    final first = search.guesses.first;
    final others = search.guesses.skip(1).toList();
    return [
      // Said by a screen reader as it changes
      Semantics(
        liveRegion: true,
        child: search.sure
            ? _Message(title: l10n.onBoardFound)
            : others.isEmpty
                ? _Message(title: l10n.onBoardMaybe, text: l10n.onBoardMaybeHint)
                : _Message(title: l10n.onBoardWhich, text: l10n.onBoardWhichHint),
      ),
      const SizedBox(height: 12),
      if (search.sure) ...[
        AppCard(
          border: Theme.of(context).colorScheme.primary,
          padding: const EdgeInsets.fromLTRB(16, 6, 16, 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _GuessRow(guess: first, now: now),
              const SizedBox(height: 10),
              FilledButton(onPressed: () => choose(first), child: Text(l10n.onBoardMine)),
            ],
          ),
        ),
        if (others.isNotEmpty) ...[
          SectionTitle(l10n.onBoardOthers),
          _Rows([for (final guess in others) _GuessRow(guess: guess, now: now, onTap: () => choose(guess))]),
        ],
      ] else
        _Rows([for (final guess in search.guesses) _GuessRow(guess: guess, now: now, onTap: () => choose(guess))]),
    ];
  }
}

/// Where the search stands, in a sentence, what to do under it
class _Message extends StatelessWidget {
  const _Message({required this.title, this.text, this.action});

  final String title;
  final String? text;
  final ({String label, IconData icon, VoidCallback onPressed})? action;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title, style: theme.textTheme.titleMedium),
          if (text != null) Padding(padding: const EdgeInsets.only(top: 4), child: Text(text!, style: theme.textTheme.bodyMedium?.copyWith(color: context.colors.muted))),
          if (action case final action?)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: OutlinedButton.icon(icon: Icon(action.icon, size: 18), label: Text(action.label), onPressed: action.onPressed),
            ),
        ],
      ),
    );
  }
}

/// Rows of one card, apart by a hairline
class _Rows extends StatelessWidget {
  const _Rows(this.rows);

  final List<Widget> rows;

  @override
  Widget build(BuildContext context) => AppCard(
        padding: EdgeInsets.zero,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final (index, row) in rows.indexed) ...[
              if (index > 0) const Divider(indent: 68, endIndent: 16),
              row,
            ],
          ],
        ),
      );
}

/// A vehicle the user may be in: its line, where it goes, what tells it from the one before or after it (its next stop and
/// when it gets there, its delay)
class _GuessRow extends StatelessWidget {
  const _GuessRow({required this.guess, required this.now, this.onTap});

  final OnBoardGuess guess;
  final DateTime now;

  /// Null in the card of the one found, which has its button
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = context.l10n;
    final line = guess.way.line;
    final given = guess.vehicle;
    final vehicle = given == null ? null : vehicleAt(given, guess.fetchedAt ?? now, now, line.mode).vehicle;
    final when = vehicle == null ? null : vehicleWhen(vehicle, now, line.mode, atStop: vehicle.expectedAt.difference(now).inSeconds < 30);
    final delay = vehicle == null ? null : vehicleDelay(vehicle);
    // Two trains a minute apart both say "2 min": the clock at their next stop, and when each left the last one, which the
    // user was there to see
    final left = vehicle?.leftAt == null ? null : guess.way.branch.stops.where((stop) => stop.id == vehicle!.fromStopId).firstOrNull;
    final muted = theme.textTheme.bodySmall?.copyWith(color: context.colors.muted);
    // The figure under the words rather than beside them once they are large
    final large = MediaQuery.textScalerOf(context).scale(10) >= 13;
    final content = Padding(
      padding: onTap == null ? const EdgeInsets.symmetric(vertical: 10) : const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      child: Row(
        children: [
          SizedBox(width: 52, child: Align(alignment: Alignment.centerLeft, child: LineBadge(line, size: 32))),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  vehicle == null ? l10n.towards(guess.way.branch.headsign) : vehicleTitle(vehicle.name, vehicle.destination ?? guess.way.branch.headsign, line: line),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.titleSmall,
                ),
                const SizedBox(height: 2),
                Text(
                  vehicle == null ? l10n.onBoardUntracked : [l10n.onBoardNextStop(vehicle.toStopName ?? ''), if (large) ...[?when, formatClock(vehicle.expectedAt)]].join(' · '),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: muted,
                ),
                if (left != null) Text(_capitalized(l10n.vehicleLeftFrom(left.name, formatClock(vehicle!.leftAt!))), maxLines: 2, overflow: TextOverflow.ellipsis, style: muted),
                if (delay != null) Text(delay, style: muted?.copyWith(color: context.colors.delayed)),
              ],
            ),
          ),
          if (when != null && !large)
            Padding(
              padding: const EdgeInsets.only(left: 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Text(when, style: theme.textTheme.titleMedium?.copyWith(fontFeatures: const [FontFeature.tabularFigures()])),
                  Text(formatClock(vehicle!.expectedAt), style: muted?.copyWith(fontFeatures: const [FontFeature.tabularFigures()])),
                ],
              ),
            ),
          if (onTap != null) Padding(padding: const EdgeInsets.only(left: 4), child: Icon(Icons.chevron_right, color: context.colors.muted)),
        ],
      ),
    );
    return onTap == null ? content : InkWell(onTap: onTap, child: content);
  }
}

String _capitalized(String text) => text.isEmpty ? text : '${text[0].toUpperCase()}${text.substring(1)}';

/// A line running where the user is, to open its page: the vehicle wasn't found
class _LineRow extends StatelessWidget {
  const _LineRow({required this.line});

  final LineSummary line;

  @override
  Widget build(BuildContext context) => InkWell(
        onTap: () => context.push(Routes.line(line.id)),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          child: Row(
            children: [
              SizedBox(width: 52, child: Align(alignment: Alignment.centerLeft, child: LineBadge(line, size: 32))),
              Expanded(child: Text(line.label, style: Theme.of(context).textTheme.titleSmall)),
              Icon(Icons.chevron_right, color: context.colors.muted),
            ],
          ),
        ),
      );
}

/// The next departures of the station the user is at, all its lines looked for mixed in time order: seated in a train
/// still at the platform, nothing but the user tells which one. Nothing away from a station.
class _StationDepartures extends ConsumerWidget {
  const _StationDepartures({required this.position});

  final LatLng position;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final station = _closest(ref.watch(stationsProvider).value ?? const []);
    if (station == null) {
      return const SizedBox.shrink();
    }
    final now = ref.watch(nowProvider).value ?? ref.watch(onBoardClockProvider)();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SectionTitle(context.l10n.onBoardDepartures(station.name), trailing: UpdatedAgo(value: ref.watch(stopDeparturesProvider(station.id)))),
        AsyncView<StopDepartures>(
          value: ref.watch(stopDeparturesProvider(station.id)),
          onRetry: () => ref.invalidate(stopDeparturesProvider(station.id)),
          data: (departures) {
            final next = _next(departures, now);
            return next.isEmpty
                ? Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    child: Text(context.l10n.onBoardNoDeparture, style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: context.colors.muted)),
                  )
                : AppCard(
                    padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
                    child: Column(
                      children: [
                        for (final (index, (:line, :destination, :departure)) in next.indexed) ...[
                          if (index > 0) const Divider(indent: 48),
                          TrainDepartureRow(
                            line: line,
                            departure: departure,
                            destination: destination,
                            now: now,
                            sayShortTrain: false,
                            onTap: () {
                              HapticFeedback.lightImpact();
                              openDepartureVehicle(context,
                                  line: line, stopId: station.id, departure: departure, destination: destination, aboard: true);
                            },
                          ).still(),
                        ],
                      ],
                    ),
                  );
          },
        ),
      ],
    );
  }

  StopAreaSummary? _closest(List<StopAreaSummary> stations) {
    StopAreaSummary? best;
    var meters = _atStation;
    for (final station in stations) {
      if (station.lines.any((line) => onBoardModes.contains(line.mode))) {
        final distance = metersBetween(position, LatLng(station.lat, station.lon));
        if (distance < meters) {
          best = station;
          meters = distance;
        }
      }
    }
    return best;
  }

  static List<({LineSummary line, String destination, Departure departure})> _next(StopDepartures departures, DateTime now) => [
        for (final row in departures.withoutDeparted().lines)
          if (onBoardModes.contains(row.line.mode))
            for (final departure in row.departures)
              if (!departure.cancelled && departure.time.isAfter(now.subtract(const Duration(minutes: 1)))) (line: row.line, destination: row.destination, departure: departure),
      ].sortedByTime().take(_departuresShown).toList();
}

extension on List<({LineSummary line, String destination, Departure departure})> {
  List<({LineSummary line, String destination, Departure departure})> sortedByTime() =>
      this..sort((a, b) => a.departure.time.compareTo(b.departure.time));
}
