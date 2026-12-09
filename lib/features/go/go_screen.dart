import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:go_router/go_router.dart';
import 'package:latlong2/latlong.dart' show LatLng;

import '../../app/routes.dart';
import '../../app/shell.dart';
import '../../app/theme.dart';
import '../../core/storage/local_store.dart';
import '../../core/platform/share.dart';
import '../../core/api/models.dart';
import '../../core/config.dart';
import '../../core/location/location_providers.dart';
import '../../core/map/map_overlay.dart';
import '../../core/platform/go_system.dart';
import '../../core/utils/colors.dart';
import '../../core/utils/time_format.dart';
import '../../core/widgets/size_reporter.dart';
import '../../core/widgets/ui.dart';
import '../../l10n/l10n.dart';
import '../journey/station_accesses.dart';
import '../journey/widgets/journey_map.dart';
import '../stops/stop_screen.dart';
import 'go_trace.dart';
import 'go_cards.dart';
import 'go_controller.dart';
import 'go_guidance.dart';
import 'go_instruction.dart';
import 'go_state.dart';
import 'go_tracker.dart';
import 'widgets/go_arrival_card.dart';
import 'widgets/go_departures_card.dart';
import 'widgets/go_exit_card.dart';
import 'widgets/go_ride_card.dart';
import 'widgets/go_top_bar.dart';
import 'widgets/go_walk_card.dart';

/// GO mode like Citymapper's, map first: its controls over the map ([GoBar] shows [GoTopBar]; on a wide screen in the
/// side panel's header, [GoPanelHeader]); the panel is one card per moment of the journey ([goCards]: a walk, each
/// ride's departures then the ride, getting out of a station, the arrival), swiped, dots over them. The card going on
/// ([goCurrentCard]) carries Citymapper's blue dot and says in its header what needs attention; the others offer "Je
/// suis ici". The page follows the card going on and the sheet fits what it shows at rest (looking at another card
/// doesn't move it). The map frames the card shown, follows the user on foot with the next turn named on it, shows a
/// station's ways out.
class GoScreen extends ConsumerStatefulWidget {
  const GoScreen({super.key});

  @override
  ConsumerState<GoScreen> createState() => _GoScreenState();
}

/// The stations' ways in and out along the journey, by move step: the best way out of the one got off at before the
/// move (and all of its ways out, for the map), the best way into the one the move ends at
typedef _Stations = ({Map<int, StationAccess> exits, Map<int, StationAccess> entrances});

class _GoScreenState extends ConsumerState<GoScreen> {
  PageController? _pages;

  /// Card shown (its index)
  int _shown = 0;

  /// Card going on when the page last followed it
  GoCard? _followed;

  /// Heights of the parts of the page, to fit the bottom sheet to the card going on
  double _top = 0;
  final _heads = <GoCard, double>{};
  bool _newCard = true;

  void _fitSheet() {
    final followed = _followed;
    final head = followed == null ? null : _heads[followed];
    if (head == null || !mounted) {
      return;
    }
    // The head as measured, in its card's frame (12 above and under it) and the page (4 above, 12 under)
    PanelSheetScope.fitContent(context, _top + head + 24 + 16 + MediaQuery.paddingOf(context).bottom, reset: _newCard);
    _newCard = false;
  }

  @override
  void dispose() {
    _pages?.dispose();
    super.dispose();
  }

  void _show(int page) => _pages?.animateToPage(page, duration: const Duration(milliseconds: 350), curve: Curves.easeOutCubic);

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(goControllerProvider);
    void back() => context.canPop() ? context.pop() : context.go(Routes.home);

    if (state == null) {
      // Ended on its own, no boarding for too long (G4): said here, the page stays
      final ended = ref.watch(goEndedProvider);
      // The session closed itself after the arrival: back where GO was launched from. Only while this page is still
      // the one shown: a button that stopped GO and opened another page ("Itinéraire retour") has the router busy with
      // it, and leaving now would win over it
      if (_pages != null && ended == null) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && (ModalRoute.of(context)?.isCurrent ?? true)) {
            leaveGo(GoRouter.of(context));
          }
        });
      }
      return ListView(
        controller: PanelScrollScope.of(context),
        padding: const EdgeInsets.fromLTRB(4, 8, 16, 24),
        children: [
          Align(
            alignment: Alignment.centerLeft,
            child: IconButton(tooltip: context.l10n.back, icon: const Icon(Icons.arrow_back), onPressed: back),
          ),
          if (ended != null) ...[
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 24, 24, 4),
              child: Text(context.l10n.goGaveUpTitle, style: Theme.of(context).textTheme.titleLarge),
            ),
            Padding(padding: const EdgeInsets.symmetric(horizontal: 24), child: Text(ended)),
          ] else
            Padding(padding: const EdgeInsets.all(24), child: Text(context.l10n.goNoJourney)),
        ],
      );
    }

    final tracker = state.tracker;
    final progress = state.progress;
    final cards = goCards(tracker);
    final stations = _stations(tracker, cards);
    final current = goCurrentCard(cards, progress, exitAlong: stations.exits[progress.step]?.along);
    final live = cards[current];

    if (_pages == null) {
      _shown = current;
      _followed = live;
      _pages = PageController(initialPage: current);
    } else if (_followed != live) {
      // Another card going on: shown, the sheet fits it
      _followed = live;
      _newCard = true;
      WidgetsBinding.instance.addPostFrameCallback((_) => _show(current));
    }
    _shown = math.min(_shown, cards.length - 1);

    return MapOverlayScope(
      overlay: _overlay(state, cards, current, stations),
      child: Column(
        children: [
          SizeReporter(
            onSize: (size) {
              _top = size.height;
              _fitSheet();
            },
            // Out of the cards' list, which may be cut off below once the sheet is lowered: dragging it moves the sheet
            child: SheetDragArea(
              child: Column(
                children: [
                  if (isWideLayout(context)) GoPanelHeader(state: state),
                  const GoSystemNotice(),
                  if (AppConfig.isDev || AppConfig.isBeta) const GoGpsStats(),
                  _Dots(count: cards.length, shown: _shown, live: current, onTap: _show),
                ],
              ),
            ),
          ),
          Expanded(
            // Swipe with a mouse or a trackpad too (desktop, web)
            child: ScrollConfiguration(
              behavior: ScrollConfiguration.of(context).copyWith(dragDevices: PointerDeviceKind.values.toSet()),
              child: PageView.builder(
                controller: _pages,
                itemCount: cards.length,
                onPageChanged: (page) => setState(() => _shown = page),
                itemBuilder: (context, page) {
                  final card = cards[page];
                  final isLive = page == current;
                  final done = page < current;
                  void onHeadSize(Size size) {
                    _heads[card] = size.height;
                    if (card == _followed) {
                      _fitSheet();
                    }
                  }

                  final Widget child = switch (card.kind) {
                    GoCardKind.walk => GoWalkCard(
                        state: state,
                        card: card,
                        live: isLive,
                        done: done,
                        onHeadSize: onHeadSize,
                        outAlong: startsWithExit(tracker, card.step) ? stations.exits[card.step]?.along ?? leaveStationMeters : 0,
                        entrance: stations.entrances[card.step]?.entrance,
                      ),
                    GoCardKind.departures => GoDeparturesCard(state: state, card: card, live: isLive, done: done, onHeadSize: onHeadSize),
                    GoCardKind.ride => GoRideCard(state: state, card: card, live: isLive, done: done, onHeadSize: onHeadSize),
                    GoCardKind.exit =>
                      GoExitCard(state: state, card: card, live: isLive, done: done, exit: stations.exits[card.step], onHeadSize: onHeadSize),
                    GoCardKind.arrival => GoArrivalCard(state: state, onHeadSize: onHeadSize),
                  };
                  return SingleChildScrollView(
                    // The bottom sheet is dragged by the list of the page shown only
                    controller: page == _shown ? PanelScrollScope.of(context) : null,
                    padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
                    child: child,
                  );
                },
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// The ways in and out of the metro and train stations of the journey, from their pages (GTFS entrances)
  _Stations _stations(GoTracker tracker, List<GoCard> cards) {
    final steps = tracker.steps;
    final exits = <int, StationAccess>{};
    final entrances = <int, StationAccess>{};
    List<StationEntrance> of(String? stopAreaId) =>
        stopAreaId == null ? const [] : ref.watch(stopAreaProvider(stopAreaId)).value?.entrances ?? const [];
    for (final card in cards) {
      if (card.kind == GoCardKind.exit) {
        final all = of(steps[card.step - 1].section.to?.stopAreaId);
        final walk = steps[card.step];
        if ((takenExit(walk.line, walk.section.accesses, all) ?? bestExit(walk.line, all)) case final best?) {
          exits[card.step] = best;
        }
      } else if (card.kind == GoCardKind.walk && card.step + 1 < steps.length && steps[card.step + 1].isRide) {
        final ride = steps[card.step + 1].section;
        final mode = ride.line?.mode;
        if (mode == TransportMode.metro || (mode?.isRail ?? false)) {
          final walk = steps[card.step];
          final all = of(ride.from?.stopAreaId);
          if ((takenEntrance(walk.line, walk.section.accesses, all) ?? bestEntrance(walk.line, all)) case final best?) {
            entrances[card.step] = best;
          }
        }
      }
    }
    return (exits: exits, entrances: entrances);
  }

  /// The journey on the map, framing the card shown: for the card going on, the stop where to board (and the user close
  /// to it) while waiting, like Citymapper; on board what is left of the ride (from the last stop passed to where to get
  /// off), the next stop marked; on foot, the user followed
  /// with the next turn named; getting out of a station, its ways out, the best one named. Close up, the ways in and out
  /// of the journey's stations, the ones taken named.
  MapOverlay _overlay(GoState state, List<GoCard> cards, int current, _Stations stations) {
    final tracker = state.tracker;
    final progress = state.progress;
    final arrived = progress.phase == GoPhase.arrived;
    final shown = cards[math.min(_shown, cards.length - 1)];
    final shownStep = shown.step < tracker.steps.length ? tracker.steps[shown.step] : null;
    final onBoardOrMoving = progress.phase == GoPhase.moving || progress.phase == GoPhase.onBoard;
    final exit = shown.kind == GoCardKind.exit ? stations.exits[shown.step] : null;
    final stationsShown = goStationsShown(tracker, shown, progress);
    final overlay = journeyOverlay(
      context,
      state.journey,
      currentSection: arrived ? state.journey.sections.length : tracker.stepOf(progress)?.sectionIndex ?? -1,
      // Faded up to where the GPS last saw the user on the way, where their dot is: never where the clock would put
      // them on board (the dot left behind in a tunnel, the faded part running ahead of it)
      currentAlong: onBoardOrMoving ? progress.along : 0,
      fitSection: shownStep?.sectionIndex,
      // The ways in and out of the stations of the move shown or in progress only
      stations: [
        for (final station in journeyStationAccesses(state.journey, watchStationEntrances(ref, state.journey)))
          if (stationsShown.contains(station.stopAreaId)) station,
      ],
      // Getting out of a station: its ways out whatever the zoom
      stationShown: exit == null ? null : tracker.steps[shown.step - 1].section.to?.stopAreaId,
    );
    final step = tracker.stepOf(progress);
    final isLive = _shown == current;
    if (exit != null) {
      return _exitOverlay(overlay, tracker, shown.step, exit);
    }
    if (isLive && step != null && progress.phase == GoPhase.waiting) {
      return MapOverlay(pins: overlay.pins, paths: overlay.paths, fit: goWaitingFit(step, state.position));
    }
    if (isLive && step != null && progress.phase == GoPhase.onBoard) {
      final stops = step.section.stops;
      final left = [for (var k = math.min(progress.stopIndex, stops.length - 1); k < stops.length; k++) LatLng(stops[k].lat, stops[k].lon)];
      final next = progress.stopIndex + 1 < stops.length ? stops[progress.stopIndex + 1] : null;
      final color = parseHexColor(step.section.line?.color, Theme.of(context).colorScheme.primary);
      return MapOverlay(
        pins: [
          ...overlay.pins,
          if (next != null) MapPin(point: LatLng(next.lat, next.lon), color: color, size: 18, label: next.name, above: false),
        ],
        paths: overlay.paths,
        fit: left.length >= 2 ? left : overlay.fit,
      );
    }
    if (isLive && progress.phase == GoPhase.moving) {
      final turn = _turnPin(state);
      final follow = goFollow(state, progress.step,
          startAlong: startsWithExit(tracker, progress.step) ? stations.exits[progress.step]?.along ?? leaveStationMeters : 0);
      // A transfer walked in the next ride's departures card, not followed yet (still in the station): the user and the
      // way to the next platform, not that ride's line (G7)
      final walking = step;
      final fit = follow == null && walking != null && walking.section.kind == SectionKind.transfer && walking.start != null
          ? [?state.position, walking.start!, ?walking.end]
          : overlay.fit;
      return MapOverlay(pins: [...overlay.pins, ?turn], paths: overlay.paths, fit: fit).withFollow(follow);
    }
    // Another ride's departures: its stop, close up
    final start = shownStep?.start;
    if (!isLive && shown.kind == GoCardKind.departures && start != null) {
      return MapOverlay(pins: overlay.pins, paths: overlay.paths, fit: [start]);
    }
    return overlay;
  }

  /// The next turn of the walk, named where it is, like Citymapper: `↰ Rue Cantin`
  MapPin? _turnPin(GoState state) {
    final step = state.tracker.stepOf(state.progress);
    // Still in the station out of a ride: no turn of the walk yet (G7)
    if (step == null || step.isRide || goInStation(state)) {
      return null;
    }
    final maneuver = nextManeuver(step, state.progress.along);
    if (maneuver == null || maneuver.meters > maneuverAhead) {
      return null;
    }
    return MapPin(
      point: step.line.pointAt(state.progress.along + maneuver.meters),
      color: walkPathColor,
      label: [maneuver.label, ?maneuver.walk.name].join(' · '),
      above: true,
      childSize: const Size(220, 44),
      image: 'callout-${maneuver.icon.codePoint}-${maneuver.walk.name ?? maneuver.label}',
      child: _MapCallout(icon: maneuver.icon, text: maneuver.walk.name ?? maneuver.label),
    );
  }

  /// Getting out of a station: its ways out on the map (the journey's overlay shows them, the best one named), framed
  /// with the start of the walk
  MapOverlay _exitOverlay(MapOverlay overlay, GoTracker tracker, int step, StationAccess exit) {
    final walk = tracker.steps[step];
    final station = tracker.steps[step - 1].end;
    return MapOverlay(
      pins: overlay.pins,
      paths: overlay.paths,
      fit: [?station, LatLng(exit.entrance.lat, exit.entrance.lon), walk.line.pointAt(math.min(walk.line.length, exit.along + 60))],
    );
  }
}

/// One dot per card over them, like Citymapper's: the one shown larger, the one going on green; a tap shows it
class _Dots extends StatelessWidget {
  const _Dots({required this.count, required this.shown, required this.live, required this.onTap});

  final int count;
  final int shown;
  final int live;
  final ValueChanged<int> onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 2, 16, 6),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          for (var index = 0; index < count; index++)
            Semantics(
              button: true,
              selected: index == shown,
              // The one going on said too: its green dot is seen, not heard
              label: index == live ? '${context.l10n.goCardOf(index + 1, count)}, ${context.l10n.goCardNow}' : context.l10n.goCardOf(index + 1, count),
              child: InkWell(
                customBorder: const CircleBorder(),
                onTap: () => onTap(index),
                child: Padding(
                  padding: const EdgeInsets.all(5),
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 200),
                    width: index == shown ? 10 : 7,
                    height: index == shown ? 10 : 7,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      // The others at 3:1 (controlOutline): the scheme's outline is a hairline, 1.2:1 on the sheet
                      color: index == live ? theme.colorScheme.primary : (index == shown ? theme.colorScheme.onSurface : context.colors.controlOutline),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// A label on the map pointing down at a place: the next turn, a station's best way out
class _MapCallout extends StatelessWidget {
  const _MapCallout({required this.icon, required this.text});

  final IconData icon;
  final String text;

  /// The map stays light in dark mode too
  static const _surface = Colors.white;

  @override
  Widget build(BuildContext context) => Align(
        alignment: Alignment.bottomCenter,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              padding: const EdgeInsets.fromLTRB(8, 5, 10, 5),
              decoration: BoxDecoration(
                color: _surface,
                borderRadius: BorderRadius.circular(8),
                boxShadow: const [BoxShadow(color: Colors.black26, blurRadius: 4, offset: Offset(0, 1))],
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(icon, size: 18, color: walkPathColor),
                  const SizedBox(width: 4),
                  Flexible(
                    child: Text(
                      text,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.labelLarge?.copyWith(color: walkPathColor, fontWeight: FontWeight.w600),
                    ),
                  ),
                ],
              ),
            ),
            CustomPaint(size: const Size(10, 6), painter: _CalloutArrow(_surface)),
          ],
        ),
      );
}

class _CalloutArrow extends CustomPainter {
  _CalloutArrow(this.color);

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final path = Path()
      ..moveTo(0, 0)
      ..lineTo(size.width, 0)
      ..lineTo(size.width / 2, size.height)
      ..close();
    canvas.drawPath(path, Paint()..color = color);
  }

  @override
  bool shouldRepaint(_CalloutArrow oldDelegate) => oldDelegate.color != color;
}

/// What the system holds back from GO (the precise position, the notifications, the Live Update), said where the
/// journey is followed, one tap from where it is granted; nothing when all is there
class GoSystemNotice extends ConsumerWidget {
  const GoSystemNotice({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final issue = ref.watch(goSystemIssueProvider).value;
    if (issue == null) {
      return const SizedBox.shrink();
    }
    final l10n = context.l10n;
    final (icon, text) = switch (issue) {
      GoSystemIssue.approximateLocation => (Icons.location_searching, l10n.goApproximateLocation),
      GoSystemIssue.notificationsOff => (Icons.notifications_off_outlined, l10n.goNotificationsOff),
      GoSystemIssue.liveUpdatesOff => (Icons.notifications_paused_outlined, l10n.goLiveUpdatesOff),
    };
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
      child: AppCard(
        padding: const EdgeInsets.all(12),
        onTap: () async {
          await ref.read(goSystemChecksProvider).fix(issue);
          ref.invalidate(goSystemIssueProvider);
        },
        child: Row(
          children: [
            Expanded(child: NoticeLine(icon: icon, text: text)),
            Icon(Icons.chevron_right, size: 20, color: context.colors.muted),
          ],
        ),
      ),
    );
  }
}

/// "GO se trompe" with an optional note: pops the note ('' without one) to mark the moment, null to give up
class _FlagDialog extends StatefulWidget {
  const _FlagDialog();

  @override
  State<_FlagDialog> createState() => _FlagDialogState();
}

class _FlagDialogState extends State<_FlagDialog> {
  final _note = TextEditingController();

  @override
  void dispose() {
    _note.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: Text(context.l10n.goFlagWrong),
        content: TextField(
          controller: _note,
          autofocus: true,
          maxLines: 3,
          minLines: 1,
          decoration: InputDecoration(hintText: context.l10n.goFlagNoteHint),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: Text(MaterialLocalizations.of(context).cancelButtonLabel)),
          FilledButton(onPressed: () => Navigator.pop(context, _note.text), child: Text(context.l10n.goFlagMark)),
        ],
      );
}

/// How the fixes come (development builds): is the device's GPS giving one a second?
class GoGpsStats extends ConsumerWidget {
  const GoGpsStats({super.key});

  /// "GO se trompe": the moment marked at once (the note only adds to it), then what the user writes
  static Future<void> _flag(BuildContext context, WidgetRef ref) async {
    final trace = ref.read(goTraceProvider);
    if (trace == null) {
      return;
    }
    final at = ref.read(goClockProvider)();
    HapticFeedback.lightImpact();
    // The note's field lives as long as its dialog: disposed with it, not as soon as it is popped (its closing
    // animation still builds the field: a controller disposed then broke the whole tree, a red screen on going back)
    final text = await showDialog<String>(context: context, useRootNavigator: true, builder: (context) => const _FlagDialog());
    if (text == null) {
      return;
    }
    await trace.flag(text, at);
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(context.l10n.goFlagged(formatClock(at)))));
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final stats = ref.watch(goFixStatsProvider);
    // Redrawn at each fix, and by the clock while none comes
    ref.watch(nowProvider);
    final interval = stats?.interval;
    final text = stats == null
        ? context.l10n.goGpsWaiting
        : context.l10n.goGpsStats(
            stats.accuracy.round(),
            interval == null ? '?' : NumberFormat('0.0', context.l10n.localeName).format(interval.inMilliseconds / 1000),
            DateTime.now().difference(stats.at).inSeconds,
          );
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 4, 0),
      child: Row(
        children: [
          Expanded(child: Text(text, style: Theme.of(context).textTheme.labelSmall?.copyWith(color: context.colors.muted))),
          // GO wrong just now: the moment marked in the trace, with what the user writes, to find it again
          IconButton(
            visualDensity: VisualDensity.compact,
            iconSize: 18,
            tooltip: context.l10n.goFlagWrong,
            icon: const Icon(Icons.flag_outlined),
            onPressed: () => _flag(context, ref),
          ),
          // The sessions' traces, to play a journey GO got wrong again in the tests
          IconButton(
            visualDensity: VisualDensity.compact,
            iconSize: 18,
            tooltip: context.l10n.goExportTrace,
            icon: const Icon(Icons.ios_share),
            onPressed: () async {
              await ref.read(goTraceProvider)?.flush();
              final text = await GoTrace.export(ref.read(localStoreProvider));
              if (context.mounted) {
                await exportText(context, title: context.l10n.goExportTrace, fileName: 'go-traces.json', text: text);
              }
            },
          ),
        ],
      ),
    );
  }
}
