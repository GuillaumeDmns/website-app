import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:latlong2/latlong.dart';

import '../../app/routes.dart';
import '../../app/shell.dart';
import '../../core/api/api_providers.dart';
import '../../core/api/models.dart';
import '../../core/location/location_providers.dart';
import '../../core/map/map_overlay.dart';
import '../../core/utils/paris_time.dart';
import '../../core/utils/time_format.dart';
import '../../core/widgets/async_view.dart';
import '../../core/widgets/line_badge.dart';
import '../../core/widgets/ui.dart';
import '../../l10n/l10n.dart';
import '../../core/widgets/day_chips.dart';
import '../home/map_stops.dart';
import '../service_hours/service_hours.dart';
import '../traffic/traffic_providers.dart';
import 'stop_screen.dart';

typedef TimetableKey = ({String stopAreaId, String lineId, DateTime date});

/// Scheduled timetable of a line at a stop area for a service day (kept while the app runs: it changes twice a day)
final timetableProvider = FutureProvider.autoDispose.family<Timetable, TimetableKey>((ref, key) {
  ref.keepAlive();
  return ref.mobilityApi.timetable(key.stopAreaId, key.lineId, date: key.date);
});

/// Scheduled timetable of a stop area, like a printed one: per line and direction, hours with their minutes. The line
/// and the day are in the URL, and the direction it opens on (`/stops/{id}/timetable?line=&date=&to=`).
class TimetableScreen extends ConsumerStatefulWidget {
  const TimetableScreen({super.key, required this.stopAreaId, this.lineId, this.date, this.towards});

  final String stopAreaId;
  final String? lineId;
  final DateTime? date;

  /// Destinations (`A / B`) of the direction to open on
  final String? towards;

  @override
  ConsumerState<TimetableScreen> createState() => _TimetableScreenState();
}

class _TimetableScreenState extends ConsumerState<TimetableScreen> {
  /// The direction shown, by its name: the days don't all have the same ones, nor in the same order;
  /// null until one is chosen: the one going [TimetableScreen.towards], else the first one
  String? _direction;

  /// Row of the current hour, scrolled to once loaded
  final _nowRow = GlobalKey();
  Object? _scrolledFor;

  /// Another line, on its first direction, or another day, in the direction shown ([direction])
  void _open({String? lineId, DateTime? date, String? direction}) {
    setState(() => _direction = direction);
    context.replace(Routes.timetable(
      widget.stopAreaId,
      lineId: lineId ?? widget.lineId,
      date: date ?? widget.date,
      towards: lineId == null ? widget.towards : null,
    ));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final stop = ref.watch(stopAreaProvider(widget.stopAreaId));
    final detail = stop.value;
    // The service day: after midnight the night's last trains are still today's, until 3:00
    final today = serviceDayAt(ref.watch(nowProvider).value ?? DateTime.now());
    final date = widget.date == null ? today : dayOf(widget.date!);
    final line = detail == null
        ? null
        : detail.lines.where((line) => line.id == widget.lineId).firstOrNull ?? detail.lines.firstOrNull;
    final timetableKey = line == null ? null : (stopAreaId: widget.stopAreaId, lineId: line.id, date: date);
    final directions = timetableKey == null
        ? const <TimetableDirection>[]
        : ref.watch(timetableProvider(timetableKey)).value?.directions ?? const <TimetableDirection>[];
    final towards = _direction ?? mostNamed(directions, (direction) => direction.name, widget.towards?.split(' / ') ?? const [])?.name;
    final shown = directions.indexWhere((direction) => direction.name == towards).clamp(0, directions.length);

    return MapOverlayScope(
      overlay: detail == null
          ? MapOverlay.empty
          : MapOverlay(
              // The stop's marker with its lines, as on its page and the map it was opened from
              pins: stopPins(
                context,
                [
                  ...ref.watch(mapStopsProvider).value ?? const <StopAreaSummary>[],
                  StopAreaSummary(id: detail.id, name: detail.name, lat: detail.lat, lon: detail.lon, lines: detail.lines),
                ],
                severities: ref.watch(lineSeveritiesProvider),
                opened: detail.id,
              ),
              fit: [LatLng(detail.lat, detail.lon)],
            ),
      child: CustomScrollView(
        controller: PanelScrollScope.of(context),
        slivers: [
          // The line, the day and the direction shown, kept in sight over the hours
          PinnedHeaderSliver(
            child: ColoredBox(
              color: theme.colorScheme.surface,
              child: Material(
                type: MaterialType.transparency,
                child: Padding(
                padding: const EdgeInsets.fromLTRB(4, 8, 0, 8),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        IconButton(
                          tooltip: context.l10n.back,
                          icon: const Icon(Icons.arrow_back),
                          onPressed: () => context.canPop() ? context.pop() : context.go(Routes.stop(widget.stopAreaId)),
                        ),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              PageTitle(context.l10n.scheduledTimetable),
                              Text(
                                detail?.name ?? '',
                                style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                    if (detail != null && line != null) ...[
                      SizedBox(
                        height: 46,
                        child: ListView(
                          scrollDirection: Axis.horizontal,
                          padding: const EdgeInsets.fromLTRB(12, 6, 12, 0),
                          children: [
                            for (final option in detail.lines)
                              Padding(
                                padding: const EdgeInsets.only(right: 6),
                                child: Tooltip(
                                  message: option.label,
                                  child: InkWell(
                                    borderRadius: BorderRadius.circular(8),
                                    onTap: option.id == line.id ? null : () => _open(lineId: option.id),
                                    child: Container(
                                      padding: const EdgeInsets.all(3),
                                      decoration: BoxDecoration(
                                        borderRadius: BorderRadius.circular(8),
                                        border: Border.all(
                                          color: option.id == line.id ? theme.colorScheme.primary : Colors.transparent,
                                          width: 2,
                                        ),
                                      ),
                                      child: LineBadge(option, size: 28),
                                    ),
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(12, 2, 12, 0),
                        // The journeys' own day chooser
                        child: DayChips(
                          day: date,
                          today: today,
                          daysAhead: 60,
                          onChanged: (day) => _open(date: day, direction: directions.elementAtOrNull(shown)?.name ?? _direction),
                        ),
                      ),
                      if (directions.length > 1)
                        // As high as its chips, whatever the text size; dragged with a mouse too
                        ScrollConfiguration(
                          behavior: ScrollConfiguration.of(context).copyWith(dragDevices: PointerDeviceKind.values.toSet()),
                          child: SingleChildScrollView(
                            scrollDirection: Axis.horizontal,
                            padding: const EdgeInsets.symmetric(horizontal: 12),
                            child: Row(
                              spacing: 8,
                              children: [
                                for (final (index, option) in directions.indexed)
                                  ChoiceChip(
                                    label: Text(context.l10n.towards(option.name), maxLines: 1, overflow: TextOverflow.ellipsis),
                                    selected: index == shown,
                                    onSelected: (_) => setState(() => _direction = option.name),
                                  ),
                              ],
                            ),
                          ),
                        ),
                    ],
                  ],
                ),
              ),
              ),
            ),
          ),
          if (detail == null)
            SliverToBoxAdapter(
              child: AsyncView(
                value: stop,
                onRetry: () => ref.invalidate(stopAreaProvider(widget.stopAreaId)),
                data: (_) => const SizedBox.shrink(),
              ),
            )
          else if (line == null)
            SliverToBoxAdapter(
              child: Padding(padding: const EdgeInsets.all(24), child: Text(context.l10n.noLineAtStop)),
            )
          else
            _TimetableBody(
              key: ValueKey('${line.id}|$date'),
              timetableKey: timetableKey!,
              today: today,
              direction: shown,
              nowRow: _nowRow,
              onLoaded: () {
                final key = '${line.id}|$date';
                if (_scrolledFor == key || date != today) {
                  return;
                }
                _scrolledFor = key;
                WidgetsBinding.instance.addPostFrameCallback((_) {
                  final row = _nowRow.currentContext;
                  if (row != null) {
                    // Below the header pinned over the list
                    Scrollable.ensureVisible(row, duration: const Duration(milliseconds: 300), alignment: 0.5);
                  }
                });
              },
            ),
        ],
      ),
    );
  }
}

class _TimetableBody extends ConsumerWidget {
  const _TimetableBody({
    super.key,
    required this.timetableKey,
    required this.today,
    required this.direction,
    required this.nowRow,
    required this.onLoaded,
  });

  final TimetableKey timetableKey;
  final DateTime today;
  final int direction;
  final GlobalKey nowRow;
  final VoidCallback onLoaded;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final timetable = ref.watch(timetableProvider(timetableKey));
    final data = timetable.value;
    if (data == null) {
      return SliverToBoxAdapter(
        child: AsyncView(
          value: timetable,
          onRetry: () => ref.invalidate(timetableProvider(timetableKey)),
          data: (_) => const SizedBox.shrink(),
        ),
      );
    }
    if (data.directions.isEmpty) {
      return SliverToBoxAdapter(
        child: Padding(padding: const EdgeInsets.all(24), child: Text(context.l10n.noDepartureThatDay)),
      );
    }
    onLoaded();

    final theme = Theme.of(context);
    final shown = data.directions[direction];
    final now = ref.watch(nowProvider).value ?? DateTime.now();
    final isToday = timetableKey.date == today;
    final next = isToday ? shown.departures.where((entry) => entry.time.isAfter(now)).firstOrNull : null;

    // Destinations other than the main one get a letter, explained below the grid
    final counts = <String, int>{};
    for (final entry in shown.departures) {
      counts[entry.destination] = (counts[entry.destination] ?? 0) + 1;
    }
    final byFrequency = counts.keys.toList()..sort((a, b) => counts[b]!.compareTo(counts[a]!));
    final letters = {
      for (final (index, destination) in byFrequency.skip(1).indexed)
        destination: String.fromCharCode(0x61 + index % 26),
    };

    // Hours of the service day: after midnight they go on (24, 25…) to stay after the evening
    final hours = <int, List<TimetableEntry>>{};
    for (final entry in shown.departures) {
      hours.putIfAbsent(serviceHour(entry.time, timetableKey.date), () => []).add(entry);
    }
    final currentHour = isToday ? serviceHour(now, timetableKey.date) : null;
    final firstShownHour = currentHour == null ? null : hours.keys.where((hour) => hour >= currentHour).firstOrNull;

    return SliverPadding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
      // Not lazy (a day is a few dozen rows): the current hour's row must exist to be scrolled to
      sliver: SliverToBoxAdapter(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              context.l10n.timetableCount(shown.departures.length, formatDay(timetableKey.date, today)),
              style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
            ),
            const SizedBox(height: 8),
            for (final MapEntry(key: hour, value: entries) in hours.entries)
              Container(
                key: hour == firstShownHour ? nowRow : null,
                padding: const EdgeInsets.symmetric(vertical: 6),
                decoration: BoxDecoration(
                  border: Border(bottom: BorderSide(color: theme.colorScheme.outlineVariant.withValues(alpha: 0.5))),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SizedBox(
                      width: scaledWidth(context, 40),
                      child: Text(
                        context.l10n.timetableHour((hour % 24).toString().padLeft(2, '0')),
                        style: TextStyle(
                          fontWeight: FontWeight.w600,
                          color: currentHour != null && hour < currentHour ? theme.colorScheme.onSurfaceVariant : null,
                        ),
                      ),
                    ),
                    Expanded(
                      child: Wrap(
                        spacing: 10,
                        runSpacing: 4,
                        children: [
                          for (final entry in entries)
                            _Minute(
                              entry: entry,
                              letter: letters[entry.destination],
                              past: isToday && !entry.time.isAfter(now),
                              next: entry == next,
                            ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            if (byFrequency.length > 1) ...[
              const SizedBox(height: 12),
              Text(context.l10n.timetableNoLetter(byFrequency.first), style: theme.textTheme.bodySmall),
              for (final MapEntry(key: destination, value: letter) in letters.entries)
                Text(context.l10n.timetableLetter(letter, destination), style: theme.textTheme.bodySmall),
            ],
            const SizedBox(height: 12),
            Text(
              context.l10n.timetableNotice,
              style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
            ),
          ],
        ),
      ),
    );
  }
}

/// Minutes of a departure, with the letter of its destination; the next one is highlighted
class _Minute extends StatelessWidget {
  const _Minute({required this.entry, required this.letter, required this.past, required this.next});

  final TimetableEntry entry;
  final String? letter;
  final bool past;
  final bool next;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final color = next
        ? theme.colorScheme.onPrimary
        : past
        ? theme.colorScheme.onSurfaceVariant
        : null;
    final text = Text.rich(
      TextSpan(
        children: [
          TextSpan(text: parisTime(entry.time).minute.toString().padLeft(2, '0')),
          if (letter != null)
            TextSpan(
              text: letter,
              style: const TextStyle(fontSize: 10, fontWeight: FontWeight.w600),
            ),
        ],
      ),
      style: TextStyle(
        color: color,
        // Those gone lighter by their weight too: fainter than the muted text, they couldn't be read
        fontWeight: next ? FontWeight.w600 : past ? FontWeight.w400 : FontWeight.w500,
        fontFeatures: const [FontFeature.tabularFigures()],
      ),
    );
    return Tooltip(
      message:
          '${context.l10n.timeTowards(formatClock(entry.time), entry.destination)}${entry.mission == null ? '' : ' (${entry.mission})'}',
      child: next
          ? Container(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              decoration: BoxDecoration(color: theme.colorScheme.primary, borderRadius: BorderRadius.circular(4)),
              child: text,
            )
          : text,
    );
  }
}
