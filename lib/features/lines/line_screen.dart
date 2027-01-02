import 'dart:async';

import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:latlong2/latlong.dart';

import '../../app/routes.dart';
import '../../app/theme.dart';
import '../../app/shell.dart';
import '../../core/api/api_providers.dart';
import '../../core/api/models.dart';
import '../../core/map/map_overlay.dart';
import '../../core/platform/share.dart';
import '../../core/utils/colors.dart';
import '../../core/utils/kept.dart';
import '../../core/widgets/async_view.dart';
import '../../core/widgets/line_badge.dart';
import '../../core/widgets/page_back_button.dart';
import '../../core/widgets/ui.dart';
import '../../core/location/location_providers.dart';
import '../../l10n/l10n.dart';
import '../favorites/favorite_star.dart';
import '../service_hours/service_hours.dart';
import '../traffic/disruption_widgets.dart';
import '../traffic/traffic_providers.dart';
import 'line_graph.dart';
import 'line_vehicles.dart';
import 'vehicle_sheet.dart';
import 'vehicle_track.dart';
import 'widgets/line_stop_tile.dart';

/// A line as the map draws it under its vehicles: its paths, its stops, and the points the camera frames
typedef _LineDrawing = ({List<MapPath> paths, List<MapPin> stops, List<LatLng> fit});

final lineDetailProvider = FutureProvider.autoDispose.family<LineDetail, String>(
  (ref, lineId) => ref.mobilityApi.line(lineId),
);

/// A line's page, opened with where the user comes from ([Routes.line]): it opens on the direction of [direction] (else
/// the one going [towards]), with the [vehicle] open or [follow]ed; those two are kept in its address while open, so
/// that going back to the page opens them again
class LineScreen extends ConsumerStatefulWidget {
  const LineScreen({super.key, required this.lineId, this.at, this.direction, this.towards, this.vehicle, this.follow = false});

  final String lineId;

  /// The stop the user comes from (its timetable there, its row put forward: L1)
  final String? at;

  /// GTFS direction id to open on
  final int? direction;

  /// A destination to open on, when the direction isn't known (a departure's)
  final String? towards;

  /// The vehicle whose sheet is open, or followed with [follow]
  final String? vehicle;
  final bool follow;

  @override
  ConsumerState<LineScreen> createState() => _LineScreenState();
}

class _LineScreenState extends ConsumerState<LineScreen> {
  /// Direction shown, null for both ways (the default: the whole line, every vehicle)
  int? _direction;

  /// Destination shown in that direction (a branch's headsign), null for all of them
  String? _destination;

  /// Measured path of each branch, computed once
  final _paths = Expando<BranchPath>();

  BranchPath _pathOf(LineBranch branch) => _paths[branch] ??= BranchPath(branch);

  /// Where the vehicles run from the last fetch on, each going on from where it was shown before it
  final _tracks = VehicleTracks();

  /// What the page shows around the vehicles, which move every second: worked out again only when it changes
  final _drawing = Kept<_LineDrawing>();
  final _graph = Kept<LineGraph>();
  final _rows = Kept<_GraphRows>();

  /// The marks of the vehicles over the stop list, by what they show: most only move from a second to the next
  var _marks = <String, Widget>{};

  /// Where the user came from applied once, the line known: the direction (or the destination) it opens on
  bool _contextApplied = false;

  /// The row of the stop the user comes from ([LineScreen.at])
  final _originKey = GlobalKey();

  /// The list scrolled to that row once, the page open
  bool _scrolledToHere = false;

  /// The stop list scrolled once to the stop the user comes from: at the top of what shows, a stop and a half above
  /// it (the vehicle coming), what comes next under it; near the end of the list, as far as it goes. Not when it shows
  /// already: the page's top stays.
  void _scrollToHere() {
    if (_scrolledToHere || widget.at == null) {
      return;
    }
    _scrolledToHere = true;
    // Once the sheet is at the page's height (it moves for 250 ms as a page opens): scrolled in the sheet as it rests
    Future<void>.delayed(const Duration(milliseconds: 300), () {
      final row = _originKey.currentContext?.findRenderObject();
      final position = _originKey.currentContext == null ? null : Scrollable.maybeOf(_originKey.currentContext!)?.position;
      final viewport = row == null ? null : RenderAbstractViewport.maybeOf(row);
      if (!mounted || row == null || position == null || viewport == null) {
        return;
      }
      final rowHeight = scaledHeight(context, LineStopTile.height);
      // Already in view with the stop after it: the page's top stays
      if (viewport.getOffsetToReveal(row, 1).offset + rowHeight <= position.pixels) {
        return;
      }
      final above = rowHeight * 1.5;
      final target = (viewport.getOffsetToReveal(row, 0).offset - above).clamp(position.minScrollExtent, position.maxScrollExtent);
      unawaited(position.animateTo(target, duration: const Duration(milliseconds: 300), curve: Curves.easeOut));
    });
  }

  void _applyContext(LineDetail detail) {
    if (_contextApplied) {
      return;
    }
    _contextApplied = true;
    final directions = detail.directions;
    var index = widget.direction == null ? -1 : directions.indexWhere((direction) => direction.directionId == widget.direction);
    final towards = widget.towards;
    // A departure's destination, or a stop's direction ("Nation / Château de Vincennes"): the branch going there
    final names = towards?.split(' / ').toList() ?? const <String>[];
    bool goesTo(LineBranch branch) => names.any((name) => branchGoesTo(branch, name));
    if (index < 0 && towards != null) {
      index = directions.indexWhere((direction) => direction.branches.any(goesTo));
    }
    // From a stop and nothing more (its badge): the direction leaving it, when only one does (a terminus, a one-way
    // street)
    final at = widget.at;
    if (index < 0 && at != null) {
      final leaving = [
        for (final (i, direction) in directions.indexed)
          if (direction.branches.any((branch) => leaves(branch, at))) i,
      ];
      if (leaving.length == 1) {
        index = leaving.single;
      }
    }
    if (index < 0) {
      return;
    }
    _direction = index;
    // Its destination too when the direction has several
    final going = {for (final branch in directions[index].branches) if (goesTo(branch)) branch.headsign};
    if (going.length == 1 && directions[index].branches.map((branch) => branch.headsign).toSet().length > 1) {
      _destination = going.single;
    }
  }

  /// A vehicle followed in the address (a link of an earlier version, when the line followed it): its page over the
  /// line's, following it, the line's address without it
  bool _reopened = false;

  void _reopen() {
    final id = widget.vehicle;
    if (id == null || !widget.follow || _reopened) {
      return;
    }
    _reopened = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) {
        return;
      }
      final router = GoRouter.of(context);
      router.replace(Routes.line(widget.lineId, at: widget.at, direction: widget.direction, towards: widget.towards));
      router.push(Routes.vehicle(widget.lineId, vehicle: id, at: widget.at, follow: true));
    });
  }

  /// Opens the vehicles of a mark of the stop list: its page for one, a choice between them for several
  Future<void> _openMark(LineSummary line, List<Vehicle> vehicles, DateTime now) async {
    if (vehicles.length == 1) {
      return _open(line, vehicles.single);
    }
    final chosen = await showVehicleChooser(context, line: line, vehicles: vehicles, now: now);
    if (chosen != null && mounted) {
      await _open(line, chosen);
    }
  }

  /// Opens [vehicle]'s page, with the stop the user came to the line from
  Future<void> _open(LineSummary line, Vehicle vehicle) =>
      context.push(Routes.vehicle(line.id, vehicle: vehicle.id, at: widget.at), extra: line);

  /// The direction the stop list follows: the one chosen, else the first one (both ways, the other direction's
  /// vehicles run up the list)
  LineDirection? _listedDirection(LineDetail detail) =>
      detail.directions.isEmpty ? null : detail.directions[(_direction ?? 0).clamp(0, detail.directions.length - 1)];

  /// The branches the filter shows: those of the direction listed, to the destination chosen
  List<LineBranch> _shownBranches(LineDetail detail) => [
        for (final branch in _listedDirection(detail)?.branches ?? const <LineBranch>[])
          if (_destination == null || branch.headsign == _destination) branch,
      ];

  /// Whether [vehicle] is in the filter: both ways every vehicle, else the direction's, to the destination chosen
  bool _matches(LineDetail detail, Vehicle vehicle) {
    final direction = _direction;
    if (direction == null) {
      return true;
    }
    return vehicle.direction == direction && (_destination == null || headsignOf(detail, vehicle) == _destination);
  }

  @override
  Widget build(BuildContext context) {
    final detail = ref.watch(lineDetailProvider(widget.lineId));
    final value = detail.value;
    if (value != null) {
      _applyContext(value);
    }

    _reopen();
    // The vehicles move every second: only the map and the stop list follow them, the rest of the page is kept
    return Consumer(
      builder: (context, ref, content) {
        final (:vehicles, :tracks, :now) = _vehicles(ref, value);
        return MapOverlayScope(
          overlay: value == null
              ? MapOverlay.empty
              : _overlay(value, vehicles, tracks, now, ref.watch(lineClosedStopsProvider(widget.lineId)).value ?? const <String>{}),
          child: content!,
        );
      },
      child: AsyncView(
        value: detail,
        onRetry: () => ref.invalidate(lineDetailProvider(widget.lineId)),
        page: true,
        data: (detail) => _content(context, detail),
      ),
    );
  }

  /// Every vehicle of the line as it is now (every second while there are some): on its segment, standing at the stop,
  /// then on to the following stops of its branch, as its track says ([VehicleTrack], which the map moves it along in
  /// between); a vehicle off the line's branches as [vehicleAt] says
  ({List<({Vehicle vehicle, double progress})> vehicles, Map<String, VehicleTrack> tracks, DateTime now}) _vehicles(
      WidgetRef ref, LineDetail? detail) {
    final fetched = ref.watch(shownLineVehiclesProvider(widget.lineId)).value;
    final now = (fetched?.vehicles.isNotEmpty ?? false)
        ? ref.watch(vehicleClockProvider).value ?? DateTime.now()
        : ref.watch(nowProvider).value ?? DateTime.now();
    if (fetched == null || detail == null) {
      return (vehicles: const [], tracks: const {}, now: now);
    }
    final tracks = _tracks.of(fetched.vehicles, fetched.fetchedAt, detail.line.mode, (vehicle) => _vehiclePath(detail, vehicle),
        from: [detail], now: DateTime.now());
    return (
      vehicles: [
        for (final vehicle in fetched.vehicles)
          tracks[vehicle.id]?.stateAt(now) ??
              vehicleAt(
                vehicle,
                fetched.fetchedAt,
                now,
                detail.line.mode,
                serves: _branchStops(detail, vehicle)?.contains,
              ),
      ],
      tracks: tracks,
      now: now,
    );
  }

  /// The path of the branch [vehicle] runs on, null when the line has no such branch
  BranchPath? _vehiclePath(LineDetail detail, Vehicle vehicle) {
    if (vehicle.direction >= detail.directions.length) {
      return null;
    }
    final branches = detail.directions[vehicle.direction].branches;
    return vehicle.branch < branches.length ? _pathOf(branches[vehicle.branch]) : null;
  }

  /// Stop areas of the branch [vehicle] runs on, null when the line has no such branch
  Set<String>? _branchStops(LineDetail detail, Vehicle vehicle) => _vehiclePath(detail, vehicle)?.served;

  /// The line under its vehicles: its paths, its stops, and what the camera frames
  _LineDrawing _draw(LineDetail detail, Set<String> closed) {
    final line = detail.line;
    final color = parseHexColor(line.color, Colors.grey);
    List<LatLng> points(LineBranch branch) => _pathOf(branch).line.points;

    // Both ways: a bus's two ways often take other streets, every direction's branches are drawn. A train's or a
    // metro's run side by side, the direction listed alone is drawn, with the stretches where the other ones serve
    // stops it doesn't (a loop run one way, the metro 10 at Auteuil)
    final everyWay = _direction == null && !line.mode.hasPlatforms;
    final shown = everyWay
        ? [for (final direction in detail.directions) ...direction.branches]
        : _shownBranches(detail);
    final served = {
      for (final branch in shown)
        for (final stop in branch.stops) stop.id,
    };
    final otherWay = [
      if (_direction == null && !everyWay)
        for (final direction in detail.directions)
          if (direction != _listedDirection(detail))
            for (final branch in direction.branches) ..._pathOf(branch).partsOff(served),
    ];
    final faded = [
      if (_direction != null)
        for (final branch in _listedDirection(detail)?.branches ?? const <LineBranch>[])
          if (!shown.contains(branch)) branch,
    ];
    // Both ways, the stops of every direction (those only the other one serves too)
    final stops = <String, StopRef>{
      for (final branch in _direction == null ? [for (final direction in detail.directions) ...direction.branches] : shown)
        for (final stop in branch.stops) stop.id: stop,
    };
    // Where the line doesn't run now: from the last stop served before closed ones to the first after (the path's end
    // past a closed terminus)
    final cut = closed.isEmpty
        ? const <List<LatLng>>[]
        : [
            for (final branch in shown)
              ..._pathOf(branch).partsOff({
                for (final stop in branch.stops)
                  if (!closed.contains(stop.id)) stop.id,
              }),
          ];
    return (
      // The branches as one path each way they are drawn: their edges under all of them, where they part or meet
      paths: [
        if (faded.isNotEmpty)
          MapPath(
            points: points(faded.first),
            parts: [for (final branch in faded.skip(1)) points(branch)],
            color: color.withValues(alpha: 0.35),
            width: 4,
          ),
        if (shown.isNotEmpty)
          MapPath(
            points: points(shown.first),
            parts: [for (final branch in shown.skip(1)) points(branch), ...otherWay],
            color: color,
            width: 6,
          ),
        if (cut.isNotEmpty)
          MapPath(points: cut.first, parts: cut.skip(1).toList(), color: Theme.of(context).colorScheme.outline, width: 6),
      ],
      stops: [
        for (final stop in stops.values)
          MapPin(
            point: LatLng(stop.lat, stop.lon),
            color: color,
            size: 8,
            opacity: closed.contains(stop.id) ? 0.35 : 1,
            label: stop.name,
            onTap: () => context.push(Routes.stop(stop.id)),
          ),
      ],
      fit: [for (final branch in shown) ...points(branch)],
    );
  }

  /// The whole line by default: every branch and every vehicle. A filter draws what it leaves out faded, the camera
  /// framing what it keeps; a section [closed] by a disruption (its stops not served) is drawn grey, its stops faded.
  MapOverlay _overlay(LineDetail detail, List<({Vehicle vehicle, double progress})> vehicles, Map<String, VehicleTrack> tracks,
      DateTime now, Set<String> closed) {
    final line = detail.line;
    final color = parseHexColor(line.color, Colors.grey);
    final drawing = _drawing.of([detail, closed, _direction, _destination, Theme.of(context).colorScheme.outline], () => _draw(detail, closed));
    final placed = [
      for (final (:vehicle, :progress) in vehicles)
        if (tracks[vehicle.id]?.placeAt(now) ?? _vehiclePath(detail, vehicle)?.place(vehicle, progress) case final place?)
          (
            vehicle: vehicle,
            place: place,
            track: tracks[vehicle.id],
            atStop: isAtStop(vehicle, progress),
            faded: !_matches(detail, vehicle),
          ),
    ]
      // The ones the filter leaves out under the others, the selected one on top
      ..sort((a, b) => _layer(a.vehicle, a.faded).compareTo(_layer(b.vehicle, b.faded)));
    return MapOverlay(
      paths: drawing.paths,
      pins: [
        ...drawing.stops,
        for (final (:vehicle, :place, :track, :atStop, :faded) in placed) ...[
          // The whole capsule turned the way it goes, with the map; the vehicle the line was opened from selected, its
          // next stop over it. The map moves both along its track in between.
          MapPin(
            point: place.point,
            color: color,
            rotation: place.heading,
            label: vehicleLabel(vehicle, now, line.mode),
            onTap: () => _open(line, vehicle),
            childSize: Size.square(VehicleCapsule.boxSize(selected: vehicle.id == widget.vehicle)),
            image: VehicleCapsule.imageName(line, atStop: atStop, selected: vehicle.id == widget.vehicle, faded: faded),
            motion: track,
            child: VehicleCapsule(line: line, atStop: atStop, selected: vehicle.id == widget.vehicle, faded: faded),
          ),
          if (vehicle.id == widget.vehicle)
            vehicleCalloutPin(vehicle, now, line.mode,
                atStop: atStop, at: place.point, motion: track, fontFamily: Theme.of(context).textTheme.bodyMedium?.fontFamily),
        ],
      ],
      fit: drawing.fit,
    );
  }

  /// Drawing order on the map: left out by the filter, then the others, then the selected one
  int _layer(Vehicle vehicle, bool faded) => vehicle.id == widget.vehicle ? 2 : faded ? 0 : 1;

  Widget _content(BuildContext context, LineDetail detail) {
    final closed = ref.watch(lineClosedStopsProvider(detail.line.id)).value ?? const <String>{};
    final theme = Theme.of(context);
    final line = detail.line;
    final color = parseHexColor(line.color, theme.colorScheme.primary);
    final shown = _shownBranches(detail);
    final direction = _direction == null ? null : _listedDirection(detail);
    final destinations = direction == null ? const <String>[] : destinationsOf(direction);

    return ListView(
      controller: PanelScrollScope.of(context),
      padding: const EdgeInsets.fromLTRB(4, 0, 16, 32),
      children: [
        // As a stop's page: the title with its star, then a row of labelled actions
        Row(
          children: [
            const PageBackButton(),
            // Its title says the same: once for a screen reader
            ExcludeSemantics(child: LineBadge(line, size: 32)),
            const SizedBox(width: 10),
            Expanded(
              child: PageTitle(line.label, large: true),
            ),
            FavoriteStar(target: LineTarget(line)),
          ],
        ),
        if (line.longName != null && line.longName != line.name && line.longName != line.label)
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 0, 0),
            child: Text(line.longName!, maxLines: 2, overflow: TextOverflow.ellipsis, style: theme.textTheme.bodySmall),
          ),
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 16, 0, 4),
          child: Row(
            // A label may take two lines: the discs stay in line
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisAlignment: MainAxisAlignment.spaceAround,
            children: [
              // The timetable at the stop the user comes from, else where the direction shown starts
              if (widget.at ?? _listedDirection(detail)?.branches.firstOrNull?.stops.firstOrNull?.id case final stopId?)
                Expanded(
                  child: RoundAction(
                    icon: Icons.schedule,
                    label: context.l10n.timetableShort,
                    // In the direction shown, if one was chosen
                    onPressed: () => context.push(Routes.timetable(
                      stopId,
                      lineId: line.id,
                      towards: _direction == null ? null : destinationsOf(_listedDirection(detail)!).join(' / '),
                    )),
                  ),
                ),
              Expanded(
                child: RoundAction(
                  icon: Icons.ios_share,
                  label: context.l10n.share,
                  onPressed: () => shareLink(context, title: line.label, location: Routes.line(line.id)),
                ),
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 12, 0, 0),
          child: _LineDisruptions(line: line),
        ),
        // Both ways, then each direction (design: direction, then destination)
        if (detail.directions.length > 1)
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 16, 0, 0),
            child: SegmentedButton<int>(
              showSelectedIcon: false,
              expandedInsets: EdgeInsets.zero,
              segments: [
                ButtonSegment(value: -1, label: Text(context.l10n.lineBothDirections, maxLines: 2, textAlign: TextAlign.center)),
                for (var i = 0; i < detail.directions.length; i++)
                  ButtonSegment(
                    value: i,
                    label: Text(directionLabel(detail.directions[i]), maxLines: 2, textAlign: TextAlign.center),
                  ),
              ],
              selected: {_direction ?? -1},
              onSelectionChanged: (selection) => setState(() {
                _direction = selection.first < 0 ? null : selection.first;
                _destination = null;
              }),
            ),
          ),
        // Its destinations, when it has several (the branches of a fork)
        if (direction != null && destinations.length > 1)
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 12, 0, 0),
            child: Consumer(builder: (context, ref, _) {
              final fetched = ref.watch(shownLineVehiclesProvider(widget.lineId)).value?.vehicles ?? const <Vehicle>[];
              int count(String destination) => fetched
                  .where((vehicle) => vehicle.direction == _direction && headsignOf(detail, vehicle) == destination)
                  .length;
              return Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  ChoiceChip(
                    label: Text(context.l10n.lineAllDestinations),
                    selected: _destination == null,
                    onSelected: (_) => setState(() {
                      _destination = null;
                          }),
                  ),
                  for (final destination in destinations)
                    ChoiceChip(
                      label: Text(count(destination) == 0 ? destination : '$destination · ${count(destination)}'),
                      selected: _destination == destination,
                      onSelected: (_) => setState(() {
                        _destination = _destination == destination ? null : destination;
                              }),
                    ),
                ],
              );
            }),
          ),
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 12, 0, 0),
          child: LineServiceHoursSummary(
            lineId: line.id,
            direction: _direction?.clamp(0, math.max(0, detail.directions.length - 1)),
            at: widget.at,
            destinations: [for (final direction in detail.directions) destinationsOf(direction)],
          ),
        ),
        if (shown.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 12, 0, 0),
            child: AppCard(
              padding: const EdgeInsets.fromLTRB(4, 8, 12, 8),
              child: Consumer(builder: (context, ref, _) {
                final (:vehicles, tracks: _, :now) = _vehicles(ref, detail);
                final listed = [
                  for (final entry in vehicles)
                    if (_matches(detail, entry.vehicle)) entry,
                ];
                // Both ways, the stops only the other direction serves too (a bus taking other streets back)
                final graph = _graph.of(
                  [detail, _direction, _destination],
                  () => lineGraph(
                    shown,
                    otherWay: _direction != null
                        ? const []
                        : [
                            for (final other in detail.directions.skip(1)) ...other.branches,
                          ],
                  ),
                );
                final fetched = ref.watch(shownLineVehiclesProvider(widget.lineId));
                final fetchedAt = fetched.value?.fetchedAt;
                final textScaler = MediaQuery.textScalerOf(context);
                // As [scaledHeight]: the rows of [LineStopTile]
                double scale(double height) => height * textScaler.scale(12) / 12;
                // The rows stay the same widgets while the vehicles move over them
                final rows = _rows.of(
                  [graph, closed, textScaler, widget.at, currentL10n],
                  () => _GraphRows(
                    line: line,
                    color: color,
                    closed: closed,
                    graph: graph,
                    scale: scale,
                    origin: widget.at,
                    originKey: _originKey,
                  ),
                );
                final marks = _VehicleMarks(
                  line: line,
                  now: now,
                  graph: graph,
                  rowY: rows.rowY,
                  placements: graphVehicles(
                    graph,
                    listed,
                    pathOf: (vehicle) => _vehiclePath(detail, vehicle),
                    runsUp: (vehicle) => vehicle.direction != (_direction ?? 0),
                  ),
                  onOpen: (vehicles) => _openMark(line, vehicles, DateTime.now()),
                  scale: scale,
                  selected: widget.vehicle,
                ).build(_marks);
                _marks = marks.kept;
                _scrollToHere();
                // The runs ending short of the terminus, said apart: "1 bus vers Petit Gennevilliers · terminus
                // partiel (travaux)" under "3 bus vers Argenteuil"
                final partial = <String, int>{};
                for (final (:vehicle, progress: _) in listed) {
                  if (partialTerminus(detail, vehicle) case final stop?) {
                    partial[stop] = (partial[stop] ?? 0) + 1;
                  }
                }
                final disruptions = partial.isEmpty
                    ? const <Disruption>[]
                    : ref.watch(lineDisruptionsProvider(line.id)).value ?? const <Disruption>[];
                final toTerminus = listed.length - partial.values.fold<int>(0, (sum, count) => sum + count);
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    // Without it, a line without vehicles reads as one where none runs
                    if (isOutOfReach(fetched))
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 4, 0, 8),
                        child: NoticeLine(icon: Icons.cloud_off, text: context.l10n.liveUnavailable, color: context.colors.muted),
                      ),
                    if (fetchedAt != null && toTerminus > 0)
                      _LiveVehiclesHeader(
                        count: toTerminus,
                        mode: line.mode,
                        destination: direction == null ? null : _destination ?? termini(direction).join(' / '),
                        fetchedAt: fetchedAt,
                        now: now,
                      ),
                    for (final MapEntry(key: stop, value: count) in partial.entries)
                      _PartialTerminusLine(
                        vehicles: vehiclesCount(line.mode, count),
                        stop: stop,
                        cause: partialTerminusCause(disruptions, stop),
                      ),
                    Stack(
                      clipBehavior: Clip.none,
                      children: [rows.column, ...marks.widgets],
                    ),
                  ],
                );
              }),
            ),
          ),
      ],
    );
  }
}

/// The rows of the stop list for a [LineGraph]: each stop on its row and lane, the lanes passing by, bending into a
/// stop where branches meet and out of it where they part; over them the vehicles on the rail ([LineVehicleMark]),
/// never on rows of their own: standing at a stop over its dot, running between two stops where they are between
/// them; several the same way between the same stops are one mark with how many they are, and when both ways run
/// there, each way's mark stands back to back with the other's, each against the stop it goes to.
class _GraphRows {
  _GraphRows({
    required this.line,
    required this.color,
    required this.closed,
    required this.graph,
    required this.scale,
    this.origin,
    this.originKey,
  }) {
    column = _column();
  }

  final LineSummary line;
  final Color color;
  final Set<String> closed;
  final LineGraph graph;

  /// The text size's scale of a row height
  final double Function(double) scale;

  /// The stop the user comes from, put forward
  final String? origin;

  /// The row of [origin] (the first one, for a stop served twice), for the list scrolled to it
  final GlobalKey? originKey;

  /// The middle of each row's height
  final rowY = <double>[];

  /// The rows, painted apart from the vehicles moving over them
  late final Widget column;

  Widget _column() {
    final width = railWidth(graph.laneCount);
    final rows = <Widget>[];
    var y = 0.0;
    var originFound = false;
    for (final row in graph.rows) {
      final isOrigin = row.stop.id == origin;
      if (row.gapBefore) {
        final gap = scale(16);
        rows.add(SizedBox(height: gap));
        y += gap;
      }
      final height = scale(LineStopTile.height);
      rowY.add(y + height / 2);
      y += height;
      rows.add(LineStopTile(
        key: isOrigin && !originFound ? originKey : null,
        stop: row.stop,
        rail: RailSpec(
          color: color,
          lane: row.lane,
          passing: row.passing,
          fromTop: row.fromTop,
          toBottom: row.toBottom,
          width: width,
        ),
        terminus: row.terminus,
        closed: closed.contains(row.stop.id),
        otherWayOnly: row.otherWayOnly,
        origin: isOrigin ? (line.mode.isRail ? currentL10n.rideYourStation : currentL10n.rideYourStop) : null,
      ));
      originFound |= isOrigin;
    }
    return RepaintBoundary(child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: rows));
  }
}

/// The vehicles over the rows of a [_GraphRows], the middles of which are [rowY]
class _VehicleMarks {
  _VehicleMarks({
    required this.line,
    required this.now,
    required this.graph,
    required this.rowY,
    required List<GraphPlacement> placements,
    required this.onOpen,
    required this.scale,
    this.selected,
  }) {
    for (final placement in placements) {
      if (placement.row case final row?) {
        (_standing[row] ??= []).add(placement);
      } else {
        (_running[placement.edge!] ??= []).add(placement);
      }
    }
  }

  final LineSummary line;
  final DateTime now;
  final LineGraph graph;
  final List<double> rowY;
  final ValueChanged<List<Vehicle>> onOpen;

  /// The text size's scale of a row height
  final double Function(double) scale;

  /// The vehicle the line was opened from, put forward
  final String? selected;

  final _standing = <int, List<GraphPlacement>>{};
  final _running = <GraphEdge, List<GraphPlacement>>{};

  /// The marks, those showing what one of [before] shows being the same widget, only moved; [kept] for the next time
  ({List<Widget> widgets, Map<String, Widget> kept}) build(Map<String, Widget> before) {
    // Wider than the capsule, for the finger; as long as it, so that two back to back stay apart
    final tapWidth = math.max(LineVehicleMark.size, 40.0);
    const box = LineVehicleMark.length;
    final kept = <String, Widget>{};
    final keyed = <String>{};
    final widgets = [
      for (final (:at, :mark) in _marks())
        Positioned(
          // Its vehicle's: the one reached with the keyboard stays it when the next fetch gives them in another order
          key: keyed.add(mark.vehicles.first.id) ? ValueKey(mark.vehicles.first.id) : null,
          left: at.dx - tapWidth / 2,
          top: at.dy - box / 2,
          width: tapWidth,
          height: box,
          child: kept[mark.look] = before[mark.look] ?? RepaintBoundary(child: mark),
        ),
    ];
    return (widgets: widgets, kept: kept);
  }

  /// The marks of the vehicles: standing at stops, then running between them
  List<({Offset at, LineVehicleMark mark})> _marks() {
    final marks = <({Offset at, LineVehicleMark mark})>[];
    // From the middle of a capsule to the dot it goes to: its nose just on the dot's edge
    const reach = LineVehicleMark.length / 2 + 2;
    const half = LineVehicleMark.length / 2;
    void add(List<GraphPlacement> placements, Offset at, {required bool atStop}) => marks.add((
          at: at,
          mark: LineVehicleMark(
            line: line,
            vehicles: [for (final placement in placements) placement.vehicle],
            reverse: placements.first.reverse,
            atStop: atStop,
            label: _label(placements),
            onOpen: onOpen,
            selected: placements.any((placement) => placement.vehicle.id == selected),
          ),
        ));

    for (final MapEntry(key: index, value: placements) in _standing.entries) {
      final at = Offset(laneX(graph.rows[index].lane), rowY[index]);
      final up = [for (final placement in placements) if (placement.reverse) placement];
      final down = [for (final placement in placements) if (!placement.reverse) placement];
      if (up.isNotEmpty && down.isNotEmpty) {
        // Both ways at the same stop: back to back over its dot
        add(up, at.translate(0, -half), atStop: true);
        add(down, at.translate(0, half), atStop: true);
      } else {
        add(placements, at, atStop: true);
      }
    }

    final rowHeight = scale(LineStopTile.height);
    for (final MapEntry(key: edge, value: placements) in _running.entries) {
      // On the stretch's lane, clear of the vehicles standing at its two stops
      final x = laneX(edge.lane);
      final top = rowY[edge.top];
      final bottom = rowY[edge.bottom];
      final low = top + reach + (_standing.containsKey(edge.top) ? half : 0);
      final high = bottom - reach - (_standing.containsKey(edge.bottom) ? half : 0);
      final middle = (top + bottom) / 2;
      final up = [for (final placement in placements) if (placement.reverse) placement];
      final down = [for (final placement in placements) if (!placement.reverse) placement];
      if (up.isNotEmpty && down.isNotEmpty) {
        // Both ways: back to back, each against the stop it goes to (around the middle when crowded)
        final room = high - low >= LineVehicleMark.length;
        add(up, Offset(x, room ? low : middle - half), atStop: false);
        add(down, Offset(x, room ? high : middle + half), atStop: false);
        continue;
      }
      // One way: where the one ahead is between the two stops; on a stretch passing by other rows, within a row of
      // the stop it left or of the one it goes to
      final reverse = placements.first.reverse;
      final ahead = placements.reduce((a, b) => (reverse ? a.share < b.share : a.share > b.share) ? a : b);
      final long = bottom - top > rowHeight * 1.5;
      final y = !long
          ? top + (bottom - top) * ahead.share
          : ahead.share < 0.5
              ? low + ahead.share * rowHeight
              : high - (1 - ahead.share) * rowHeight;
      add(placements, Offset(x, low <= high ? y.clamp(low, high) : middle), atStop: false);
    }
    return marks;
  }

  /// What a screen reader says of a mark: its vehicle, or how many and the one ahead
  String _label(List<GraphPlacement> placements) {
    final first = vehicleLabel(placements.first.vehicle, now, line.mode);
    return placements.length == 1 ? first : '${vehiclesCount(line.mode, placements.length)} · $first';
  }
}

/// The headsign of the branch [vehicle] runs on, null when the line has no such branch
String? headsignOf(LineDetail detail, Vehicle vehicle) {
  if (vehicle.direction >= detail.directions.length) {
    return null;
  }
  final branches = detail.directions[vehicle.direction].branches;
  return vehicle.branch < branches.length ? branches[vehicle.branch].headsign : null;
}

/// Whether [branch] leaves the stop area [stopId]: it serves it before its terminus
bool leaves(LineBranch branch, String stopId) {
  final index = branch.stops.indexWhere((stop) => stop.id == stopId);
  return index >= 0 && index < branch.stops.length - 1;
}

/// The destinations of [direction]'s branches, the busiest first
List<String> destinationsOf(LineDirection direction) {
  final trips = <String, int>{};
  for (final branch in direction.branches) {
    trips[branch.headsign] = (trips[branch.headsign] ?? 0) + branch.tripCount;
  }
  return trips.keys.toList()..sort((a, b) => trips[b]!.compareTo(trips[a]!));
}

/// A stop's name to compare with another source's: lower case, without accents nor punctuation
String plainName(String name) {
  const accents = {'à': 'a', 'â': 'a', 'ä': 'a', 'ç': 'c', 'é': 'e', 'è': 'e', 'ê': 'e', 'ë': 'e', 'î': 'i', 'ï': 'i',
    'ô': 'o', 'ö': 'o', 'ù': 'u', 'û': 'u', 'ü': 'u', 'ÿ': 'y', 'œ': 'oe'};
  final lower = name.toLowerCase().split('').map((char) => accents[char] ?? char).join();
  return lower.replaceAll(RegExp(r'[^a-z0-9]+'), ' ').trim();
}

/// Whether [branch] goes to [destination], a departure's: its headsign (a stop area, "La Défense") or its last stop
/// (a quay, "La Défense (voie Perronet Nord)"), the one starting with the other's words
bool branchGoesTo(LineBranch branch, String destination) {
  final plain = plainName(destination);
  bool resembles(String name) {
    final other = plainName(name);
    return other.isNotEmpty && (other == plain || plain.startsWith('$other ') || other.startsWith('$plain '));
  }

  return resembles(branch.headsign) || (branch.stops.isNotEmpty && resembles(branch.stops.last.name));
}

/// The stop where [vehicle] ends its run short of its branch's terminus, as the real time says (a bus turned back
/// before it for works): its destination named after a stop of its branch other than the last, and none of its
/// direction's destinations. Null when it runs to a terminus or its destination is no stop of its branch.
String? partialTerminus(LineDetail detail, Vehicle vehicle) {
  final destination = vehicle.destination;
  if (destination == null || vehicle.direction >= detail.directions.length) {
    return null;
  }
  final direction = detail.directions[vehicle.direction];
  if (vehicle.branch >= direction.branches.length) {
    return null;
  }
  final plain = plainName(destination);
  if (plain.isEmpty || destinationsOf(direction).any((terminus) => plainName(terminus) == plain)) {
    return null;
  }
  final stops = direction.branches[vehicle.branch].stops;
  for (final (index, stop) in stops.indexed) {
    if (plainName(stop.name) == plain) {
      return index < stops.length - 1 ? stop.name : null;
    }
  }
  return null;
}

/// Why a run ends at [stop]: the kind of the line's active disruption naming it (works, or another trouble), null when
/// none does
DisruptionCategory? partialTerminusCause(List<Disruption> disruptions, String stop) {
  final plain = plainName(stop);
  for (final disruption in disruptions) {
    if (!disruption.active || disruption.category == DisruptionCategory.elevator) {
      continue;
    }
    if (plainName('${disruption.title ?? ''} ${disruption.message ?? ''}').contains(plain)) {
      return disruption.category;
    }
  }
  return null;
}

/// [direction]'s termini, the busiest first
List<String> termini(LineDirection direction) => destinationsOf(direction);

/// `Vers Gare Montparnasse`, `Vers Aéroport CDG 2 / Mitry - Claye`, `Vers Mantes-la-Jolie +2`
String directionLabel(LineDirection direction) {
  final all = termini(direction);
  return switch (all.length) {
    0 => '',
    1 || 2 => currentL10n.towards(all.join(' / ')),
    _ => currentL10n.lineDirectionMore(all.first, all.length - 1),
  };
}

/// Traffic state of the line, then its disruptions
class _LineDisruptions extends ConsumerWidget {
  const _LineDisruptions({required this.line});

  final LineSummary line;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final disruptions = ref.watch(lineDisruptionsProvider(line.id));
    final theme = Theme.of(context);
    // Disruptions are a bonus: a failure only shows a short line
    return switch (disruptions) {
      AsyncValue(:final value?) when value.where((d) => d.active).isEmpty => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(severityIcon(null), size: 18, color: severityColor(null, theme.colorScheme)),
              const SizedBox(width: 6),
              Text(
                severityLabel(null),
                style: TextStyle(color: severityColor(null, theme.colorScheme), fontWeight: FontWeight.w600),
              ),
            ],
          ),
          if (value.isNotEmpty) DisruptionList(disruptions: value),
        ],
      ),
      AsyncValue(:final value?) => DisruptionList(disruptions: value),
      AsyncValue(:final error?) => Text(context.l10n.trafficUnavailable('$error'), style: theme.textTheme.bodySmall),
      _ => const LinearProgressIndicator(),
    };
  }
}

/// Over the stop list, under how many vehicles run this way: those ending their run short of the terminus, and why
/// when a disruption of the line names the stop
class _PartialTerminusLine extends StatelessWidget {
  const _PartialTerminusLine({required this.vehicles, required this.stop, required this.cause});

  /// `1 bus`
  final String vehicles;
  final String stop;
  final DisruptionCategory? cause;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final why = switch (cause) {
      DisruptionCategory.works => l10n.partialTerminusWorks,
      null => null,
      _ => l10n.partialTerminusDisruption,
    };
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 0, 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 1),
            child: Icon(cause == DisruptionCategory.works ? worksIcon : Icons.u_turn_left, size: 15, color: context.colors.warning),
          ),
          const SizedBox(width: 6),
          Expanded(
            child: Text.rich(
              TextSpan(children: [
                TextSpan(text: l10n.towardsVehicles(vehicles, stop), style: const TextStyle(fontWeight: FontWeight.w600)),
                TextSpan(text: ' · ${why == null ? l10n.partialTerminus : '${l10n.partialTerminus} ($why)'}'),
              ]),
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
        ],
      ),
    );
  }
}

/// Over the stop list: how many vehicles run this way and how fresh their positions are, `9 trains vers Pont de Sèvres
/// · relevé il y a 20 s` (design 2c)
class _LiveVehiclesHeader extends StatelessWidget {
  const _LiveVehiclesHeader({
    required this.count,
    required this.mode,
    required this.destination,
    required this.fetchedAt,
    required this.now,
  });

  final int count;
  final TransportMode mode;

  /// Where they go, null for both ways
  final String? destination;
  final DateTime fetchedAt;
  final DateTime now;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = context.l10n;
    final destination = this.destination;
    final vehicles = switch (mode) {
      TransportMode.tram when destination == null => l10n.liveTramsCount(count),
      TransportMode.bus || TransportMode.noctilien when destination == null => l10n.liveBusesCount(count),
      _ when destination == null => l10n.liveTrainsCount(count),
      TransportMode.tram => l10n.liveTrams(count, destination),
      TransportMode.bus || TransportMode.noctilien => l10n.liveBuses(count, destination),
      _ => l10n.liveTrains(count, destination),
    };
    final seconds = math.max(0, now.difference(fetchedAt).inSeconds);
    final ago = seconds < 60 ? l10n.liveFetchedSecondsAgo(seconds) : l10n.liveFetchedMinutesAgo(seconds ~/ 60);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 0, 8),
      child: Row(
        children: [
          Container(
            width: 7,
            height: 7,
            decoration: BoxDecoration(color: context.colors.live, shape: BoxShape.circle),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text.rich(
              TextSpan(
                children: [
                  TextSpan(text: vehicles, style: const TextStyle(fontWeight: FontWeight.w600)),
                  TextSpan(text: ' · $ago', style: TextStyle(color: context.colors.muted)),
                ],
              ),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall,
            ),
          ),
        ],
      ),
    );
  }
}
