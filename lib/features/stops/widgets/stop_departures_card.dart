import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:go_router/go_router.dart';

import '../../../app/routes.dart';
import '../../../app/theme.dart';
import '../../../core/api/models.dart';
import '../../../core/offline/offline_banner.dart';
import '../../../core/utils/time_format.dart';
import '../../../core/widgets/departure_time.dart';
import '../../../core/widgets/line_badge.dart';
import '../../../core/widgets/still.dart';
import '../../../core/widgets/ui.dart';
import '../../../l10n/l10n.dart';
import '../../journey/journey_labels.dart';
import '../../service_hours/service_hours.dart';

/// Next departures of a stop area, one row per line and destination (Citymapper's "nearby" card).
class StopDeparturesCard extends ConsumerWidget {
  const StopDeparturesCard({super.key, required this.departures, required this.now, this.maxRows = 6, this.onLongPress, this.hours});

  final StopDepartures departures;

  /// The stop's service today, for a row's last departure; none while unknown
  final StopServiceHours? hours;
  final DateTime now;
  final int maxRows;

  /// Long press (right click): saving the stop, around
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final departures = shownDepartures(ref, this.departures, now);
    final stop = departures.stop;
    // The next departure first, whatever the line and destination (never in the order of their names)
    final rows = nextFirst(departures.lines.where((line) => line.departures.isNotEmpty));
    final hidden = rows.length - maxRows;

    return AppCard(
      onTap: () => context.push(Routes.stop(stop.id)),
      onLongPress: onLongPress,
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(child: Text(stop.name, style: theme.textTheme.titleSmall, maxLines: _nameLines(context), overflow: TextOverflow.ellipsis)),
              if (stop.distance case final meters?) WalkingDistance(meters: meters),
            ],
          ),
          if (!departures.realtimeAvailable)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: NoticeLine(icon: Icons.schedule, text: context.l10n.realtimeUnavailable),
            ),
          const SizedBox(height: 6),
          if (rows.isEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text(context.l10n.noDepartureTwoHours, style: theme.textTheme.bodySmall),
            ),
          for (final (index, row) in rows.take(maxRows).indexed) ...[
            if (index > 0) const Divider(indent: 48),
            LineDeparturesRow(
              row: row,
              now: now,
              realtimeAvailable: departures.realtimeAvailable,
              last: lastOf(hours, row),
              sayShortTrain: shortTrainsDiffer(rows.where((other) => other.line.id == row.line.id)),
            ).still(),
          ],
          if (hidden > 0)
            Padding(
              padding: const EdgeInsets.only(top: 6, bottom: 6, left: 48),
              child: Text(
                context.l10n.otherDirections(hidden),
                style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.primary, fontWeight: FontWeight.w600),
              ),
            ),
        ],
      ),
    );
  }
}

/// `puis 12 et 47 min`: the departures after the first one (cancelled ones left out), at most [count]; null without
/// any. On the app's scale of nearness ([departureLabel]), lowered within the sentence (`puis à quai et 10 min`), the
/// minutes counted once (`12 et 47 min`), the same one twice said once (`puis 2 min ×2`); one unit in the sentence: as
/// soon as one of them is an hour away or more, they are all said as clock times (`puis 23:25 et 23:53`, never
/// `puis 53 min et 23:53`).
String? followingDepartures(List<Departure> departures, DateTime now, {TransportMode? mode, int count = 2}) {
  final following = departures.skip(1).where((departure) => !departure.cancelled).take(count).toList();
  final clock = RegExp(r'^\d\d?:\d\d$');
  final asClocks = following.any((departure) => clock.hasMatch(departureLabel(departure, now, mode: mode)));
  final labels = [
    for (final departure in following)
      asClocks ? formatClock(departure.time) : inSentence(departureLabel(departure, now, mode: mode)),
  ];
  if (labels.isEmpty) {
    return null;
  }
  // The same label in a row once, how many times beside it
  final counted = <(String, int)>[];
  for (final label in labels) {
    if (counted.isNotEmpty && counted.last.$1 == label) {
      counted.last = (label, counted.last.$2 + 1);
    } else {
      counted.add((label, 1));
    }
  }
  if (counted.length == 1 && counted.single.$2 > 1) {
    return currentL10n.thenDepartures('${counted.single.$1} ×${counted.single.$2}');
  }
  final unit = RegExp(r'^(\d+)[\s\u00a0]*min$');
  final allMinutes = labels.every(unit.hasMatch);
  final items = allMinutes ? [for (final label in labels) unit.firstMatch(label)!.group(1)!] : labels;
  final joined = items.length == 1
      ? items.single
      : '${items.sublist(0, items.length - 1).join(', ')} ${currentL10n.and} ${items.last}';
  return currentL10n.thenDepartures(allMinutes ? '$joined\u00a0min' : joined);
}

/// A destination's or a stop's name on two lines with a large text rather than cut: `Marne-la-Vallée C…`
int _nameLines(BuildContext context) => MediaQuery.textScalerOf(context).scale(1) >= 1.3 ? 2 : 1;

/// Whether a short train among [rows] (a line's at a stop) is worth saying: only when another one is said long, not when
/// they all are short (Bécon) or their length is unknown
bool shortTrainsDiffer(Iterable<LineDepartures> rows) =>
    rows.any((row) => row.departures.any((departure) => departure.trainLength == TrainLength.long));

/// The last departure today of [row]'s direction among its departures, from its stop's [hours] ([lastDepartureOf])
Departure? lastOf(StopServiceHours? hours, LineDepartures row) {
  final line = hours?.lines.where((line) => line.line.id == row.line.id).firstOrNull;
  return line == null ? null : lastDepartureOfLine(line, row.departures, row.destination);
}

/// A stop's rows (a line towards a destination), the next departure first: the order of the home page's cards
List<LineDepartures> nextFirst(Iterable<LineDepartures> rows) {
  DateTime? first(LineDepartures row) => row.departures.where((departure) => !departure.cancelled).firstOrNull?.time;
  return [...rows]..sort((a, b) {
      final (x, y) = (first(a), first(b));
      return x == null || y == null ? (x == null ? (y == null ? 0 : 1) : -1) : x.compareTo(y);
    });
}

/// Line badge, the destination in clear, the next departure large on the right; the following ones under the
/// destination (`puis 12 et 47 min`), with what there is to know about the first one: only scheduled, its platform
class LineDeparturesRow extends StatelessWidget {
  /// The row, made again only when it says something else
  Widget still() => Still(
        key: ValueKey((row.line.id, row.destination)),
        look: [
          row,
          realtimeAvailable,
          last,
          showBadge,
          approach,
          followed,
          sayShortTrain,
          onTap == null,
          onLongPress == null,
          for (final departure in row.departures) departureLabel(departure, now, mode: row.line.mode),
        ],
        child: this,
      );

  const LineDeparturesRow({
    super.key,
    required this.row,
    required this.now,
    this.realtimeAvailable = true,
    this.onTap,
    this.onLongPress,
    this.showBadge = true,
    this.approach,
    this.followed = false,
    this.last,
    this.sayShortTrain = true,
  });

  final LineDepartures row;

  /// False when its short trains are no different from the others of the line there (all of them short: Bécon)
  final bool sayShortTrain;

  /// Its direction's last departure today among those listed: said first in the warning color (`Dernier départ`,
  /// `Dernier à 00:33`), the following ones listed up to it
  final Departure? last;
  final DateTime now;

  /// False under its line's header (a stop's page): its place kept, the destinations in line with the header's text
  final bool showBadge;

  /// Where the vehicle of its next departure is, `à 2 arrêts d'ici`, before the following departures
  final String? approach;

  /// One of its departures is followed ("Me notifier"): a bell by its destination
  final bool followed;

  /// False when the whole stop only has scheduled times, already said above its rows
  final bool realtimeAvailable;
  final VoidCallback? onTap;

  /// Long press: following its next departure
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) {
    final departures = row.departures;
    final first = departures.firstOrNull;
    // Large text: fewer times, so that the line stays readable
    final textScale = MediaQuery.textScalerOf(context).scale(1);
    final upToLast = last == null ? departures : departures.sublist(0, departures.indexOf(last!).clamp(0, departures.length));
    final following = last == first ? null : followingDepartures(upToLast, now, mode: row.line.mode, count: textScale >= 1.3 ? 1 : 2);
    final lastNote = switch (last) {
      null => null,
      final last when last == first => context.l10n.lastDeparture,
      final last => context.l10n.lastDepartureAt(formatClock(last.aimedTime ?? last.time)),
    };
    // Its last departure first, never cut off at the end of the line (`Dernier à 00:33 · puis 12 et 30 min`)
    final lastFirst = lastNote != null;
    final notes = [
      ?lastNote,
      ?approach,
      ?following,
      if (first != null && !first.realtime && !first.cancelled && realtimeAvailable) context.l10n.goScheduled,
      // Kept whole when the line wraps: never "voie" at the end of one line and "B" on the next
      ?platformLabel(row.line, first?.platform)?.replaceAll(' ', '\u00a0'),
      if (sayShortTrain && first != null && first.shortTrain && !first.cancelled) context.l10n.shortTrain,
      ?first?.note,
    ];
    // `puis 12 et 47 min · voie 2` goes on from the departure on the right; alone, a note starts its own line
    final capitalized = !((following != null && approach == null && !lastFirst) || notes.isEmpty);
    final mutedStyle = Theme.of(context).textTheme.bodySmall?.copyWith(
      color: context.colors.muted,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    final details = notes.isEmpty
        ? null
        : TextSpan(children: [
            for (final (index, note) in notes.indexed) ...[
              if (index > 0) const TextSpan(text: ' · '),
              TextSpan(
                text: index == 0 && capitalized ? '${note[0].toUpperCase()}${note.substring(1)}' : note,
                style: note == lastNote ? TextStyle(color: context.colors.warning, fontWeight: FontWeight.w600) : null,
              ),
            ],
          ]);
    final content = Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        children: [
          SizedBox(width: 48, child: showBadge ? Align(alignment: Alignment.centerLeft, child: LineBadge(row.line, size: 28)) : null),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    if (followed) const FollowedBell(),
                    Flexible(
                      child: Text(
                        row.destination,
                        maxLines: _nameLines(context),
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontWeight: FontWeight.w500, fontSize: 15),
                      ),
                    ),
                  ],
                ),
                if (details != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    // Read after the next departure, below
                    child: ExcludeSemantics(
                      excluding: first != null,
                      child: Text.rich(
                        details,
                        // Large text: on two lines rather than cut to "puis 1 min · Mé…"
                        maxLines: textScale >= 1.3 ? 2 : 1,
                        overflow: TextOverflow.ellipsis,
                        style: mutedStyle,
                      ),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(width: 12),
          if (first != null && first.cancelled)
            // Which one is cancelled: its planned time, struck through
            Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                DepartureTime(first, now: now, mode: row.line.mode, emphasized: true),
                Text(formatClock(first.aimedTime ?? first.time), style: mutedStyle?.copyWith(decoration: TextDecoration.lineThrough)),
              ],
            )
          else if (first != null)
            DepartureTime(first, now: now, mode: row.line.mode, emphasized: true),
          // A screen reader says the next departure, then the following ones: "puis 4 et 7 min, 1 min" as it is laid out
          if (first != null && details != null) Semantics(label: details.toPlainText(), child: const SizedBox.shrink()),
        ],
      ),
    );
    return onTap == null && onLongPress == null ? content : InkWell(onTap: onTap, onLongPress: onLongPress, child: content);
  }
}

/// A train line's departures from a stop as one board in time order, its destinations mixed, like a station's (and
/// Citymapper's): up to where every destination's departures are known, since the feed gives [perDestination] of each
/// and a frequent destination's run out sooner
List<({Departure departure, String destination})> trainBoard(List<LineDepartures> rows, {required int perDestination}) {
  DateTime? horizon;
  for (final row in rows) {
    if (row.departures.length >= perDestination) {
      final last = row.departures.last.time;
      horizon = horizon == null || last.isBefore(horizon) ? last : horizon;
    }
  }
  return [
    for (final row in rows)
      for (final departure in row.departures)
        if (horizon == null || !departure.time.isAfter(horizon)) (departure: departure, destination: row.destination),
  ]..sort((a, b) {
      // In the order of the times printed (a train on time shows its planned minute, `RetimedClock.shown`: sorted on
      // the expected times, 18:57 came before 18:56), then of the expected ones
      final printed = _printedMinute(a.departure).compareTo(_printedMinute(b.departure));
      return printed != 0 ? printed : a.departure.time.compareTo(b.departure.time);
    });
}

/// The minute a train's row prints: its planned time on time, else its expected one
DateTime _printedMinute(Departure departure) {
  final shown = RetimedClock.shown(departure.time, departure.aimedTime, delayed: departure.delayed).toUtc();
  return DateTime.utc(shown.year, shown.month, shown.day, shown.hour, shown.minute);
}

/// A train of a station's board: its time and delay, mission code and destination, then the time until it leaves
/// and its platform on the right
class TrainDepartureRow extends StatelessWidget {
  /// The row, made again only when it says something else
  Widget still() => Still(
        key: ValueKey((line.id, destination, departure.trainNumber, departure.aimedTime ?? departure.time)),
        look: [
          line,
          departure,
          destination,
          last,
          showBadge,
          followed,
          sayShortTrain,
          onTap == null,
          onLongPress == null,
          departureLabel(departure, now, mode: line.mode),
        ],
        child: this,
      );

  const TrainDepartureRow({
    super.key,
    required this.line,
    required this.departure,
    required this.destination,
    required this.now,
    this.onTap,
    this.onLongPress,
    this.followed = false,
    this.showBadge = true,
    this.last = false,
    this.sayShortTrain = true,
  });

  /// False when its being short is no different from the other trains of its board (all of them short)
  final bool sayShortTrain;

  final LineSummary line;

  /// False under its line's header (a stop's page): its place kept, in line with the header's text
  final bool showBadge;

  /// The last train of its direction today: `Dernier` by its mission, in the warning color
  final bool last;
  final Departure departure;
  final String destination;
  final DateTime now;
  final VoidCallback? onTap;

  /// Long press: following this departure
  final VoidCallback? onLongPress;

  /// Followed ("Me notifier"): a bell by its mission
  final bool followed;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = context.colors;
    const figures = [FontFeature.tabularFigures()];
    final largeText = MediaQuery.textScalerOf(context).scale(1) >= 1.3;
    final clock = departure.cancelled
        ? Text(
          formatClock(departure.aimedTime ?? departure.time),
          style: const TextStyle(
            fontWeight: FontWeight.w600,
            fontSize: 15,
            fontFeatures: figures,
            decoration: TextDecoration.lineThrough,
          ),
        )
        // Delayed or early: the planned time struck through, the new one beside it
        : RetimedClock(
          time: departure.time,
          planned: departure.aimedTime,
          delayed: departure.delayed,
          style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 15),
        );
    final mission = departure.mission == null
        ? null
        : Text(departure.mission!, style: theme.textTheme.bodySmall?.copyWith(fontWeight: FontWeight.w600, letterSpacing: 0.5));
    final content = Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        children: [
          SizedBox(width: 48, child: showBadge ? Align(alignment: Alignment.centerLeft, child: LineBadge(line, size: 28)) : null),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // Large text: the mission by the time, the destination on the whole width under them
                if (mission != null && largeText)
                  Wrap(spacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [clock, mission])
                else
                  clock,
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (followed) const FollowedBell(),
                    if (last)
                      Padding(
                        padding: const EdgeInsets.only(right: 6),
                        child: Text(
                          context.l10n.lastTrain,
                          style: theme.textTheme.bodySmall?.copyWith(color: colors.warning, fontWeight: FontWeight.w600),
                        ),
                      ),
                    if (mission != null && !largeText) Padding(padding: const EdgeInsets.only(right: 6), child: mission),
                    Expanded(child: Text(destination, maxLines: _nameLines(context), overflow: TextOverflow.ellipsis, style: theme.textTheme.bodySmall)),
                  ],
                ),
                // Where to wait on the platform, what the real time says of this stop
                if ([if (sayShortTrain && departure.shortTrain && !departure.cancelled) context.l10n.shortTrain, ?departure.note] case final notes
                    when notes.isNotEmpty)
                  Text(
                    _capitalized(notes.join(' · ')),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall?.copyWith(color: colors.muted),
                  ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              DepartureTime(departure, now: now, mode: line.mode, emphasized: true),
              if (platformLabel(line, departure.platform) case final label?)
                Text('${label[0].toUpperCase()}${label.substring(1)}', style: theme.textTheme.bodySmall?.copyWith(color: colors.muted)),
            ],
          ),
        ],
      ),
    );
    return onTap == null && onLongPress == null ? content : InkWell(onTap: onTap, onLongPress: onLongPress, child: content);
  }
}

/// A departure followed ("Me notifier", the long press): a bell before it
class FollowedBell extends StatelessWidget {
  const FollowedBell({super.key});

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(right: 4),
        child: Tooltip(
          message: context.l10n.departureFollowed,
          child: Icon(Icons.notifications_active, size: 16, color: Theme.of(context).colorScheme.primary),
        ),
      );
}

String _capitalized(String text) => text.isEmpty ? text : '${text[0].toUpperCase()}${text.substring(1)}';
