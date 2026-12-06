import 'dart:async';

import 'dart:math' as math;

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
import '../../core/widgets/async_view.dart';
import '../../core/widgets/line_badge.dart';
import '../../core/widgets/size_reporter.dart';
import '../../core/widgets/ui.dart';
import '../../core/location/location_providers.dart';
import '../../l10n/l10n.dart';
import '../favorites/favorite_widgets.dart';
import '../service_hours/service_hours.dart';
import '../traffic/disruption_widgets.dart';
import '../traffic/traffic_providers.dart';
import 'line_graph.dart';
import 'line_vehicles.dart';
import 'vehicle_sheet.dart';
import 'widgets/line_stop_tile.dart';
import 'widgets/vehicle_follow_card.dart';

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

  /// Vehicle the map keeps in view ("Suivre" in its sheet), until stopped or gone: the page is then its card alone,
  /// the sheet lowered to it
  String? _followed;

  /// The vehicle followed as last seen: found again in a fetch where its id changed ([sameVehicle])
  Vehicle? _followedSeen;

  /// The sheet is fitted to the follow card anew (a vehicle just followed)
  bool _newFollow = false;

  void _follow(Vehicle vehicle) {
    setState(() {
      _followed = vehicle.id;
      _followedSeen = vehicle;
      _newFollow = true;
    });
    _keepInAddress(vehicle: vehicle.id, follow: true);
  }

  void _stopFollowing() {
    setState(() {
      _followed = null;
      _followedSeen = null;
    });
    PanelSheetScope.unfit(context);
    _keepInAddress();
  }

  /// The page's address with the vehicle open or followed (none: neither), the rest of where the user came from kept:
  /// going back to the page opens them again ([_reopen]). The same page, its state kept.
  void _keepInAddress({String? vehicle, bool follow = false}) {
    if (!mounted || (widget.vehicle == vehicle && widget.follow == follow)) {
      return;
    }
    GoRouter.of(context).replace(Routes.line(
      widget.lineId,
      at: widget.at,
      direction: widget.direction,
      towards: widget.towards,
      vehicle: vehicle,
      follow: follow,
    ));
  }

  /// Where the user came from applied once, the line known: the direction (or the destination) it opens on
  bool _contextApplied = false;

  void _applyContext(LineDetail detail) {
    if (_contextApplied) {
      return;
    }
    _contextApplied = true;
    final directions = detail.directions;
    var index = widget.direction == null ? -1 : directions.indexWhere((direction) => direction.directionId == widget.direction);
    final towards = widget.towards;
    if (index < 0 && towards != null) {
      index = directions.indexWhere((direction) => direction.branches.any((branch) => branch.headsign == towards));
    }
    if (index < 0) {
      return;
    }
    _direction = index;
    // Its destination too when the direction has several
    if (towards != null &&
        directions[index].branches.any((branch) => branch.headsign == towards) &&
        directions[index].branches.map((branch) => branch.headsign).toSet().length > 1) {
      _destination = towards;
    }
  }

  /// The vehicle of the address opened again once it is fetched, while the page is the one shown: opened from
  /// elsewhere with it, or back from a page its sheet opened (a stop)
  bool _reopening = false;

  void _reopen(LineSummary line, List<({Vehicle vehicle, double progress})> vehicles) {
    final id = widget.vehicle;
    if (id == null || _reopening || _opened != null || _followed != null || !(ModalRoute.of(context)?.isCurrent ?? false)) {
      return;
    }
    final vehicle = vehicles.where((entry) => entry.vehicle.id == id).firstOrNull?.vehicle;
    if (vehicle == null) {
      return;
    }
    _reopening = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _reopening = false;
      if (!mounted || _opened != null || _followed != null) {
        return;
      }
      widget.follow ? _follow(vehicle) : unawaited(_open(line, vehicle));
    });
  }

  /// The vehicle followed among [vehicles]: by its id, else the same one in a new fetch (its id then taken); null
  /// when gone
  ({Vehicle vehicle, double progress})? _followedIn(List<({Vehicle vehicle, double progress})> vehicles) {
    final id = _followed;
    if (id == null) {
      return null;
    }
    final byId = vehicles.where((entry) => entry.vehicle.id == id).firstOrNull;
    if (byId != null) {
      _followedSeen = byId.vehicle;
      return byId;
    }
    final seen = _followedSeen;
    final found = seen == null ? null : sameVehicle(seen, [for (final entry in vehicles) entry.vehicle]);
    if (found == null) {
      return null;
    }
    _followedSeen = found;
    _followed = found.id;
    return vehicles.firstWhere((entry) => entry.vehicle.id == found.id);
  }

  /// Vehicle whose sheet is open, shown selected on the map like the one followed
  String? _opened;

  /// Opens the vehicles of a mark of the stop list: its sheet for one, a choice between them for several
  Future<void> _openMark(LineSummary line, List<Vehicle> vehicles, DateTime now) async {
    if (vehicles.length == 1) {
      return _open(line, vehicles.single);
    }
    final chosen = await showVehicleChooser(context, line: line, vehicles: vehicles, now: now);
    if (chosen != null && mounted) {
      await _open(line, chosen);
    }
  }

  /// Opens [vehicle]'s sheet, the vehicle selected on the map while it is open and kept in the page's address: closed
  /// to open another page (a stop of it), going back opens it again
  Future<void> _open(LineSummary line, Vehicle vehicle) async {
    setState(() => _opened = vehicle.id);
    if (_followed == null) {
      _keepInAddress(vehicle: vehicle.id);
    }
    final left = await showVehicleSheet(context, line: line, vehicle: vehicle, onFollow: () => _follow(vehicle));
    if (mounted && _opened == vehicle.id) {
      setState(() => _opened = null);
      // Closed here (not followed, no page opened from it): out of the address
      if (left != true && _followed == null) {
        _keepInAddress();
      }
    }
  }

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

    // The vehicles move every second: only the map and the stop list follow them, the rest of the page is kept. Back
    // while a vehicle is followed stops following it and stays on the line
    return PopScope(
      canPop: _followed == null,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _followed != null) {
          _stopFollowing();
        }
      },
      child: Consumer(
      builder: (context, ref, content) {
        final (:vehicles, :now) = _vehicles(ref, value);
        if (value != null) {
          _reopen(value.line, vehicles);
        }
        return MapOverlayScope(
          overlay: value == null
              ? MapOverlay.empty
              : _overlay(value, vehicles, now, ref.watch(lineClosedStopsProvider(widget.lineId)).value ?? const <String>{}),
          child: content!,
        );
      },
      child: AsyncView(
        value: detail,
        onRetry: () => ref.invalidate(lineDetailProvider(widget.lineId)),
        page: true,
        data: (detail) => _content(context, detail),
      ),
    ),
    );
  }

  /// Every vehicle of the line, moved along between two fetches (every second while there are some): on their
  /// segment, standing at the stop, then on to the following stops of their branch
  ({List<({Vehicle vehicle, double progress})> vehicles, DateTime now}) _vehicles(WidgetRef ref, LineDetail? detail) {
    final fetched = ref.watch(lineVehiclesProvider(widget.lineId)).value;
    final now = (fetched?.vehicles.isNotEmpty ?? false)
        ? ref.watch(vehicleClockProvider).value ?? DateTime.now()
        : ref.watch(nowProvider).value ?? DateTime.now();
    if (fetched == null || detail == null) {
      return (vehicles: const [], now: now);
    }
    return (
      vehicles: [
        for (final vehicle in fetched.vehicles)
          vehicleAt(
            vehicle,
            fetched.fetchedAt,
            now,
            detail.line.mode,
            serves: _branchStops(detail, vehicle)?.contains,
          ),
      ],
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
  static Set<String>? _branchStops(LineDetail detail, Vehicle vehicle) {
    if (vehicle.direction >= detail.directions.length) {
      return null;
    }
    final branches = detail.directions[vehicle.direction].branches;
    return vehicle.branch < branches.length ? {for (final stop in branches[vehicle.branch].stops) stop.id} : null;
  }

  /// The whole line by default: every branch and every vehicle. A filter draws what it leaves out faded, the camera
  /// framing what it keeps; a section [closed] by a disruption (its stops not served) is drawn grey, its stops faded.
  MapOverlay _overlay(LineDetail detail, List<({Vehicle vehicle, double progress})> vehicles, DateTime now, Set<String> closed) {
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
    _followedIn(vehicles);
    final chosen = _followed ?? _opened;
    final placed = [
      for (final (:vehicle, :progress) in vehicles)
        if (vehicle.direction < detail.directions.length &&
            vehicle.branch < detail.directions[vehicle.direction].branches.length)
          if (_pathOf(detail.directions[vehicle.direction].branches[vehicle.branch])
                  .place(vehicle, progress)
              case final place?)
            (
              vehicle: vehicle,
              place: place,
              atStop: isAtStop(vehicle, progress),
              // Following one, the others faded like the line under its ride
              faded: !_matches(detail, vehicle) || (_followed != null && vehicle.id != _followed),
            ),
    ]
      // The ones the filter leaves out under the others, the selected one on top
      ..sort((a, b) => _layer(a.vehicle, a.faded, chosen).compareTo(_layer(b.vehicle, b.faded, chosen)));
    final fontFamily = Theme.of(context).textTheme.bodyMedium?.fontFamily;
    // A vehicle followed: its own ride, terminus to terminus, over the rest of the line faded; the part it ran faded too
    final ride = _rideOf(detail, vehicles);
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
    return MapOverlay(
      // The branches as one path each way they are drawn: their edges under all of them, where they part or meet
      paths: ride != null
          ? [
              MapPath(
                points: points(shown.isNotEmpty ? shown.first : ride.branch),
                parts: [for (final branch in [...shown.skip(1), ...faded]) points(branch), ...otherWay],
                color: color.withValues(alpha: 0.25),
                width: 4,
              ),
              if (ride.done.length >= 2) MapPath(points: ride.done, color: color.withValues(alpha: 0.45), width: 6),
              if (ride.ahead.length >= 2) MapPath(points: ride.ahead, color: color, width: 7),
            ]
          : [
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
      pins: [
        for (final stop in stops.values)
          MapPin(
            point: LatLng(stop.lat, stop.lon),
            color: color,
            size: 8,
            // Following a vehicle, its stops ahead only shown fully, those it served faded like the part it ran, the
            // others like the rest of the line
            opacity: closed.contains(stop.id)
                ? 0.35
                : ride == null || ride.stopsAhead.contains(stop.id)
                    ? 1
                    : ride.stopsDone.contains(stop.id)
                        ? 0.45
                        : 0.25,
            label: stop.name,
            onTap: () => context.push(Routes.stop(stop.id)),
          ),
        for (final (:vehicle, :place, :atStop, :faded) in placed) ...[
          // The whole capsule turned the way it goes, with the map
          MapPin(
            point: place.point,
            color: color,
            rotation: place.heading,
            label: vehicleLabel(vehicle, now, line.mode),
            onTap: () => _open(line, vehicle),
            childSize: Size.square(VehicleCapsule.boxSize(selected: vehicle.id == chosen)),
            image: VehicleCapsule.imageName(line, atStop: atStop, selected: vehicle.id == chosen, faded: faded),
            child: VehicleCapsule(line: line, atStop: atStop, selected: vehicle.id == chosen, faded: faded),
          ),
          if (vehicle.id == chosen) _callout(vehicle, now, line.mode, atStop: atStop, at: place.point, fontFamily: fontFamily),
        ],
      ],
      fit: [for (final branch in shown) ...points(branch)],
    ).withFollow(_followView(placed));
  }

  /// The ride of the vehicle followed: its branch, cut where it is (the part run, the part ahead); null when none is
  /// followed or it isn't placed on its branch
  ({LineBranch branch, List<LatLng> done, List<LatLng> ahead, Set<String> stopsDone, Set<String> stopsAhead})? _rideOf(
      LineDetail detail, List<({Vehicle vehicle, double progress})> vehicles) {
    final followed = _followed;
    if (followed == null) {
      return null;
    }
    for (final (:vehicle, :progress) in vehicles) {
      if (vehicle.id != followed || vehicle.direction >= detail.directions.length) {
        continue;
      }
      final branches = detail.directions[vehicle.direction].branches;
      if (vehicle.branch >= branches.length) {
        return null;
      }
      final branch = branches[vehicle.branch];
      final path = _pathOf(branch);
      final along = path.alongOf(vehicle, progress)?.along;
      if (along == null) {
        return null;
      }
      final (done, ahead) = path.line.split(along);
      // The stop it is at still ahead: it hasn't left it; a stop served twice (a loop) ahead when it comes again
      final stopsDone = <String>{}, stopsAhead = <String>{};
      for (final (index, id) in path.stopIds.indexed) {
        (path.stopAlongs[index] >= along - 30 ? stopsAhead : stopsDone).add(id);
      }
      return (branch: branch, done: done, ahead: ahead, stopsDone: stopsDone, stopsAhead: stopsAhead);
    }
    return null;
  }

  /// Drawing order on the map: left out by the filter, then the others, then the selected one
  static int _layer(Vehicle vehicle, bool faded, String? chosen) => vehicle.id == chosen ? 2 : faded ? 0 : 1;

  /// Over the selected vehicle: its next stop, when it gets there and its delay
  static MapPin _callout(
    Vehicle vehicle,
    DateTime now,
    TransportMode mode, {
    required bool atStop,
    required LatLng at,
    String? fontFamily,
  }) {
    final stop = vehicle.toStopName ?? '';
    final when = vehicleWhen(vehicle, now, mode, atStop: atStop);
    final delay = vehicleDelay(vehicle);
    final callout = VehicleCallout(stop: stop, when: when, delay: delay, fontFamily: fontFamily);
    return MapPin(
      point: at,
      color: Colors.black,
      above: true,
      childSize: VehicleCallout.sizeOf(stop: stop, when: when, delay: delay, fontFamily: fontFamily),
      image: callout.imageName,
      child: callout,
    );
  }

  /// The camera on the vehicle followed, north up; it stops when the vehicle is gone
  MapFollow? _followView(List<({Vehicle vehicle, VehiclePlacement place, bool atStop, bool faded})> placed) {
    final followed = _followed;
    if (followed == null) {
      return null;
    }
    final place = placed.where((entry) => entry.vehicle.id == followed).firstOrNull?.place;
    if (place == null) {
      // Gone: the page back to the whole line
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _followed == followed) {
          _stopFollowing();
        }
      });
      return null;
    }
    return MapFollow.overhead(place.point);
  }

  /// The vehicle followed: its card alone, the sheet lowered to it (the map above keeping the vehicle in view)
  Widget _followContent(BuildContext context, LineDetail detail) {
    final line = detail.line;
    return ListView(
      controller: PanelScrollScope.of(context),
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
      children: [
        SizeReporter(
          onSize: (size) {
            if (!mounted || _followed == null) {
              return;
            }
            PanelSheetScope.fitContent(context, size.height + 4 + 16 + MediaQuery.paddingOf(context).bottom, reset: _newFollow);
            _newFollow = false;
          },
          child: Consumer(builder: (context, ref, _) {
            final (:vehicles, :now) = _vehicles(ref, detail);
            final followed = _followedIn(vehicles);
            if (followed == null) {
              return const SizedBox(height: 120);
            }
            return VehicleFollowCard(
              line: line,
              vehicle: followed.vehicle,
              atStop: isAtStop(followed.vehicle, followed.progress),
              now: now,
              fetchedAt: ref.watch(lineVehiclesProvider(widget.lineId)).value?.fetchedAt,
              onStops: () => _open(line, followed.vehicle),
              onStop: _stopFollowing,
            );
          }),
        ),
      ],
    );
  }

  Widget _content(BuildContext context, LineDetail detail) {
    if (_followed != null) {
      return _followContent(context, detail);
    }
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
        Row(
          children: [
            IconButton(tooltip: context.l10n.back, icon: const Icon(Icons.arrow_back), onPressed: () => context.pop()),
            const Spacer(),
            FavoriteLineButton(line: line),
            IconButton(
              tooltip: context.l10n.share,
              icon: const Icon(Icons.ios_share),
              onPressed: () => shareLink(
                context,
                title: line.label,
                location: Routes.line(line.id),
              ),
            ),
          ],
        ),
        Padding(
          padding: const EdgeInsets.only(left: 12),
          child: Row(
            children: [
              LineBadge(line, size: 44),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(line.label, style: theme.textTheme.headlineSmall),
                    if (line.longName != null && line.longName != line.name && line.longName != line.label)
                      Text(line.longName!, maxLines: 2, overflow: TextOverflow.ellipsis, style: theme.textTheme.bodySmall),
                  ],
                ),
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 16, 0, 0),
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
              final fetched = ref.watch(lineVehiclesProvider(widget.lineId)).value?.vehicles ?? const <Vehicle>[];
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
          child: LineServiceHoursSummary(lineId: line.id, direction: (_direction ?? 0).clamp(0, math.max(0, detail.directions.length - 1))),
        ),
        if (shown.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 12, 0, 0),
            child: AppCard(
              padding: const EdgeInsets.fromLTRB(4, 8, 12, 8),
              child: Consumer(builder: (context, ref, _) {
                final (:vehicles, :now) = _vehicles(ref, detail);
                final listed = [
                  for (final entry in vehicles)
                    if (_matches(detail, entry.vehicle)) entry,
                ];
                // Both ways, the stops only the other direction serves too (a bus taking other streets back)
                final graph = lineGraph(
                  shown,
                  otherWay: _direction != null
                      ? const []
                      : [
                          for (final other in detail.directions.skip(1)) ...other.branches,
                        ],
                );
                final fetchedAt = ref.watch(lineVehiclesProvider(widget.lineId)).value?.fetchedAt;
                final rows = _GraphRows(
                  line: line,
                  color: color,
                  now: now,
                  closed: closed,
                  graph: graph,
                  placements: graphVehicles(
                    graph,
                    listed,
                    pathOf: (vehicle) => _vehiclePath(detail, vehicle),
                    runsUp: (vehicle) => vehicle.direction != (_direction ?? 0),
                  ),
                  onOpen: (vehicles) => _openMark(line, vehicles, now),
                  scale: MediaQuery.textScalerOf(context).scale,
                );
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (fetchedAt != null && listed.isNotEmpty)
                      _LiveVehiclesHeader(
                        count: listed.length,
                        mode: line.mode,
                        destination: direction == null ? null : _destination ?? termini(direction).join(' / '),
                        fetchedAt: fetchedAt,
                        now: now,
                      ),
                    rows.build(),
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
    required this.now,
    required this.closed,
    required this.graph,
    required List<GraphPlacement> placements,
    required this.onOpen,
    required this.scale,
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
  final Color color;
  final DateTime now;
  final Set<String> closed;
  final LineGraph graph;
  final ValueChanged<List<Vehicle>> onOpen;

  /// The text size's scale of a row height
  final double Function(double) scale;

  final _standing = <int, List<GraphPlacement>>{};
  final _running = <GraphEdge, List<GraphPlacement>>{};

  /// The middle of each row's height
  final _rowY = <double>[];

  /// The rows, the vehicles over them
  Widget build() {
    final width = railWidth(graph.laneCount);
    final rows = <Widget>[];
    var y = 0.0;
    for (final row in graph.rows) {
      if (row.gapBefore) {
        final gap = scale(16);
        rows.add(SizedBox(height: gap));
        y += gap;
      }
      final height = scale(LineStopTile.height);
      _rowY.add(y + height / 2);
      y += height;
      rows.add(LineStopTile(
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
      ));
    }
    // Wider than the capsule, for the finger; as long as it, so that two back to back stay apart
    final tapWidth = math.max(LineVehicleMark.size, 40.0);
    const box = LineVehicleMark.length;
    return Stack(
      clipBehavior: Clip.none,
      children: [
        Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: rows),
        for (final (:at, :mark) in _marks())
          Positioned(left: at.dx - tapWidth / 2, top: at.dy - box / 2, width: tapWidth, height: box, child: mark),
      ],
    );
  }

  /// The marks of the vehicles: standing at stops, then running between them
  List<({Offset at, Widget mark})> _marks() {
    final marks = <({Offset at, Widget mark})>[];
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
          ),
        ));

    for (final MapEntry(key: index, value: placements) in _standing.entries) {
      final at = Offset(laneX(graph.rows[index].lane), _rowY[index]);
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
      final top = _rowY[edge.top];
      final bottom = _rowY[edge.bottom];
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

/// The destinations of [direction]'s branches, the busiest first
List<String> destinationsOf(LineDirection direction) {
  final trips = <String, int>{};
  for (final branch in direction.branches) {
    trips[branch.headsign] = (trips[branch.headsign] ?? 0) + branch.tripCount;
  }
  return trips.keys.toList()..sort((a, b) => trips[b]!.compareTo(trips[a]!));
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
