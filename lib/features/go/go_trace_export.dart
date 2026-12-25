import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/theme.dart';
import '../../core/api/models.dart';
import '../../core/platform/share.dart';
import '../../core/storage/local_store.dart';
import '../../core/utils/paris_time.dart';
import '../../core/utils/time_format.dart';
import '../../core/widgets/line_badge.dart';
import '../../l10n/l10n.dart';
import '../journey/journey_labels.dart';
import 'go_trace.dart';

/// What tells a session kept by [GoTrace] from the others in the list to export: where it went, by which lines, when,
/// and what the user said in it
class GoTraceSummary {
  const GoTraceSummary({
    required this.id,
    required this.start,
    required this.end,
    required this.from,
    required this.to,
    required this.lines,
    required this.flags,
    required this.taken,
  });

  /// [session] as [GoTrace.read] gives it
  factory GoTraceSummary.of(Map<String, Object?> session) {
    final id = session['id'] as String? ?? '';
    final events = [for (final event in (session['events'] as List?) ?? const []) if (event is Map) event.cast<String, Object?>()];
    DateTime? at(Map<String, Object?>? event) => DateTime.tryParse(event?['t'] as String? ?? '');
    final start = DateTime.tryParse(id) ?? at(events.firstOrNull) ?? DateTime.fromMillisecondsSinceEpoch(0);
    JourneyOption? journey;
    final json = events.where((event) => event['kind'] == 'start').firstOrNull?['journey'];
    if (json is Map) {
      try {
        journey = JourneyOption.fromJson(json.cast<String, dynamic>());
      } on Object {
        // A journey an older version wrote differently: the session is still listed, by its time
      }
    }
    final rides = journey?.rides ?? const [];
    // From the first ride's stop to the last one's: the walks' ends are "Ma position" and an address
    final from = rides.isEmpty ? journey?.sections.firstOrNull?.from?.name : rides.first.from?.name;
    final to = rides.isEmpty ? journey?.sections.lastOrNull?.to?.name : rides.last.to?.name;
    return GoTraceSummary(
      id: id,
      start: start,
      end: at(events.lastOrNull) ?? start,
      from: from == null ? null : stopName(from),
      to: to == null ? null : stopName(to),
      lines: [for (final ride in rides) ?ride.line],
      flags: events.where((event) => event['kind'] == 'flag').length,
      taken: events.any((event) => event['kind'] == 'taken'),
    );
  }

  final String id;
  final DateTime start;

  /// The last event: a session stopped at once lasts nothing
  final DateTime end;
  final String? from;
  final String? to;
  final List<LineSummary> lines;

  /// "GO se trompe" marked
  final int flags;

  /// The train taken given on the arrival card
  final bool taken;
}

/// The sessions [GoTrace] keeps, the latest first, each exported on its own (`go-trace-2026-12-08_0904.json`, the
/// file `traces/` keeps), or all of them; from GO's page and from the settings in the development and beta builds:
/// exporting a past session doesn't need a new one started
Future<void> showGoTraceExport(BuildContext context, WidgetRef ref) async {
  final trace = ref.read(goTraceProvider);
  await trace?.flush();
  final sessions = await GoTrace.read(ref.read(localStoreProvider));
  if (!context.mounted) {
    return;
  }
  await showModalBottomSheet<void>(
    context: context,
    useRootNavigator: true,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (_) => GoTraceList(sessions: sessions, current: trace?.sessionId, onExport: (chosen) async {
      final l10n = context.l10n;
      if (context.mounted) {
        await exportText(
          context,
          title: l10n.goTracesTitle,
          fileName: chosen.length == 1 ? GoTrace.fileName(chosen.single['id'] as String? ?? '') : 'go-traces.json',
          text: GoTrace.export(chosen),
        );
      }
    }),
  );
}

/// The list of [showGoTraceExport]
class GoTraceList extends StatelessWidget {
  const GoTraceList({super.key, required this.sessions, required this.current, required this.onExport});

  /// The latest last, as kept
  final List<Map<String, Object?>> sessions;

  /// The session GO follows now
  final String? current;
  final Future<void> Function(List<Map<String, Object?>> sessions) onExport;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final latestFirst = sessions.reversed.toList();
    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.8),
        child: ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.fromLTRB(0, 0, 0, 16),
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 4),
              child: Text(l10n.goTracesTitle, style: theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w600)),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
              child: Text(
                sessions.isEmpty ? l10n.goTracesNone : l10n.goTracesHint(GoTrace.sessions),
                style: theme.textTheme.bodyMedium?.copyWith(color: context.colors.muted),
              ),
            ),
            for (final session in latestFirst)
              _SessionTile(
                summary: GoTraceSummary.of(session),
                current: session['id'] == current,
                onTap: () async {
                  Navigator.of(context).pop();
                  await onExport([session]);
                },
              ),
            if (sessions.length > 1)
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton.icon(
                    icon: const Icon(Icons.ios_share, size: 18),
                    label: Text(l10n.goTracesAll),
                    onPressed: () async {
                      Navigator.of(context).pop();
                      await onExport(sessions);
                    },
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _SessionTile extends StatelessWidget {
  const _SessionTile({required this.summary, required this.current, required this.onTap});

  final GoTraceSummary summary;
  final bool current;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final colors = context.colors;
    final clock = DateFormat.Hm(l10n.localeName);
    final when = '${formatDay(summary.start, DateTime.now())} · ${clock.format(parisTime(summary.start))}–${clock.format(parisTime(summary.end))}'
        ' · ${formatDuration(summary.end.difference(summary.start).inSeconds)}';
    final route = [?summary.from, ?summary.to].join(' → ');
    // GO following it now in green, mistakes marked in the warning color: the sessions worth exporting
    final said = [
      if (current) (l10n.goTraceInProgress, theme.colorScheme.primary),
      if (summary.flags > 0) (l10n.goTraceFlags(summary.flags), colors.warning),
      if (summary.taken) (l10n.goTraceTaken, colors.muted),
    ];
    return ListTile(
      onTap: onTap,
      title: Text(route.isEmpty ? clock.format(parisTime(summary.start)) : route, maxLines: 2, overflow: TextOverflow.ellipsis),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SizedBox(height: 4),
          Wrap(
            spacing: 4,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              if (summary.lines.isEmpty)
                Text(l10n.goTraceWalk, style: theme.textTheme.bodySmall?.copyWith(color: colors.muted))
              else
                for (final line in summary.lines) LineBadge(line, size: 22),
            ],
          ),
          const SizedBox(height: 4),
          Text(when, style: theme.textTheme.bodySmall?.copyWith(color: colors.muted)),
          if (said.isNotEmpty)
            Text.rich(
              TextSpan(children: [
                for (final (index, (text, color)) in said.indexed) ...[
                  if (index > 0) TextSpan(text: ' · ', style: TextStyle(color: colors.muted)),
                  TextSpan(text: text, style: TextStyle(color: color)),
                ],
              ]),
              style: theme.textTheme.bodySmall?.copyWith(fontWeight: FontWeight.w600),
            ),
        ],
      ),
      trailing: const Icon(Icons.ios_share, size: 20),
    );
  }
}
