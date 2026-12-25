import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:latlong2/latlong.dart';

import '../../app/routes.dart';
import '../../app/shell.dart';
import '../../app/theme.dart';
import '../../core/api/models.dart';
import '../../core/location/location_providers.dart';
import '../../core/map/map_overlay.dart';
import '../../core/utils/colors.dart';
import '../../core/utils/kept.dart';
import '../../core/utils/punctuality.dart';
import '../../core/widgets/async_view.dart';
import '../../core/widgets/departure_time.dart';
import '../../core/widgets/line_badge.dart';
import '../../core/widgets/page_back_button.dart';
import '../../core/widgets/size_reporter.dart';
import '../../l10n/l10n.dart';
import '../../core/platform/go_system.dart';
import '../../core/widgets/ui.dart';
import '../follow/departure_follow.dart';
import '../go/go_controller.dart';
import '../go/widgets/go_top_bar.dart';
import '../journey/journey_labels.dart';
import '../lines/line_screen.dart';
import '../lines/line_vehicles.dart';
import '../lines/vehicle_sheet.dart';
import '../lines/vehicle_track.dart';
import '../lines/widgets/vehicle_follow_card.dart';
import '../on_board/get_off.dart';
import '../on_board/get_off_sheet.dart';
import 'vehicle_ride.dart';

/// A vehicle's page, a page of the panel like a stop's (Q1): the map above framed on it and its next stops, its ride
/// down a rail ([VehicleRide]) opened on where it is, its actions. Opened from a departure of a stop ([at] and the
/// departure's [trainNumber] or [aimed] time there: the backend finds its journey, `/lines/{id}/run`), or from a
/// line's vehicle ([vehicle]); [follow]ed, the page is its follow card and the map keeps it in view. [line] (the one
/// tapped) shows at once, before the line's detail comes.
class VehicleScreen extends ConsumerStatefulWidget {
  const VehicleScreen({
    super.key,
    required this.lineId,
    this.vehicle,
    this.at,
    this.trainNumber,
    this.aimed,
    this.towards,
    this.follow = false,
    this.aboard = false,
    this.line,
  });

  final String lineId;
  final String? vehicle;

  /// The stop the user comes from: in bold on the ride
  final String? at;
  final String? trainNumber;
  final DateTime? aimed;

  /// The departure's destination, until its journey is found
  final String? towards;
  final bool follow;

  /// The user said they are in it, or picked it at the platform [at] ("Je suis à bord"): they may be told when to get off
  final bool aboard;
  final LineSummary? line;

  @override
  ConsumerState<VehicleScreen> createState() => _VehicleScreenState();
}

class _VehicleScreenState extends ConsumerState<VehicleScreen> {
  /// As in the line's latest vehicles, found again from fetch to fetch ([sameVehicle])
  Vehicle? _latest;

  /// Framed once, when it is known where the vehicle is: the user then moves the map as they like
  List<LatLng>? _fit;

  /// The map keeps the vehicle in view, the page is its card
  late bool _following = widget.follow;

  /// The sheet is fitted to the follow card anew (just followed)
  bool _newFollow = false;

  /// Following, every stop shown rather than the follow card ("Tous ses arrêts"): the map still keeps it in view
  bool _allStops = false;

  final _paths = Expando<BranchPath>();

  BranchPath _pathOf(LineBranch branch) => _paths[branch] ??= BranchPath(branch);

  /// Where it runs from the last fetch on ([VehicleTrack]), going on from where it was shown before the fetch; the map
  /// moves it, and the camera following it, along it in between
  VehicleTrack? _track;
  final _trackKept = Kept<VehicleTrack?>();

  VehicleTrack? _trackOf(Vehicle vehicle, DateTime fetchedAt, TransportMode mode, BranchPath path) =>
      _track = _trackKept.of([vehicle, fetchedAt, path], () => VehicleTrack.of(vehicle, fetchedAt, mode, path)?.continuing(_track, DateTime.now()));

  RunQuery get _query => (
        lineId: widget.lineId,
        vehicle: widget.vehicle,
        stop: widget.vehicle == null ? widget.at : null,
        trainNumber: widget.vehicle == null ? widget.trainNumber : null,
        aimed: widget.vehicle == null ? widget.aimed : null,
      );

  void _setFollowing(bool following) {
    final wasCard = _following && !_allStops;
    setState(() {
      _following = following;
      _newFollow = following;
      _allStops = false;
    });
    if (!following && wasCard) {
      PanelSheetScope.unfit(context);
    }
    // In the page's address: coming back to it follows again
    GoRouter.of(context).replace(Routes.vehicle(
      widget.lineId,
      vehicle: widget.vehicle,
      at: widget.at,
      trainNumber: widget.trainNumber,
      aimed: widget.aimed,
      towards: widget.towards,
      follow: following,
      aboard: widget.aboard,
    ), extra: widget.line);
  }

  @override
  Widget build(BuildContext context) {
    final detailAsync = ref.watch(lineDetailProvider(widget.lineId));
    final detail = detailAsync.value;
    final line = detail?.line ?? widget.line;
    final runAsync = ref.watch(shownVehicleRunProvider(_query));
    final vehiclesAsync = ref.watch(shownLineVehiclesProvider(widget.lineId));
    final fetched = vehiclesAsync.value;
    final now = (fetched?.vehicles.isNotEmpty ?? false)
        ? ref.watch(vehicleClockProvider).value ?? DateTime.now()
        : ref.watch(nowProvider).value ?? DateTime.now();
    final mode = line?.mode ?? TransportMode.bus;
    final color = parseHexColor(line?.color, Theme.of(context).colorScheme.primary);

    // The vehicle among the line's: by its id, else the run's, else the one seen last, else (its journey not found:
    // a bus's departure has no planned time, the backend looks for one) the one due at the stop then
    final vehicles = fetched?.vehicles ?? const <Vehicle>[];
    final byId = widget.vehicle == null ? null : vehicles.where((vehicle) => vehicle.id == widget.vehicle).firstOrNull;
    final searched = runAsync.value;
    final due = widget.vehicle != null || searched != null || runAsync.isLoading ? null : _dueAtStop(vehicles);
    // (not where it was last seen, once the server is out of reach)
    final latest = vehiclesAsync.hasValue ? _latest : null;
    final known = byId ?? latest ?? searched?.vehicle ?? due;
    // Its journey by its id, once found that way
    final run = searched ??
        (due == null && latest == null
            ? null
            : ref.watch(shownVehicleRunProvider((lineId: widget.lineId, vehicle: (latest ?? due)!.id, stop: null, trainNumber: null, aimed: null))).value);
    final found = known == null ? null : sameVehicle(known, vehicles);
    if (found != null) {
      _latest = found;
    }
    final vehicle = found ?? known;
    final branch = detail == null ? null : rideBranch(detail, vehicle, run);
    final track = found == null || fetched == null || branch == null ? null : _trackOf(found, fetched.fetchedAt, mode, _pathOf(branch));
    final placed = vehicle == null || fetched == null || found == null
        ? null
        : track?.stateAt(now) ??
            vehicleAt(vehicle, fetched.fetchedAt, now, mode, serves: branch == null ? null : {for (final stop in branch.stops) stop.id}.contains);
    final ride = rideOf(run: run, vehicle: placed?.vehicle ?? vehicle, progress: placed?.progress, mode: mode, now: now);
    // In it ("Je suis à bord"): told when to get off at one of its next stops. Picked at the platform, once it is there
    final boarded = !widget.aboard || detail == null ? null : getOffRide(ride, placed?.vehicle ?? vehicle, detail);
    final getOff = boarded != null && branch != null && mayBeAboard(boarded, widget.at) && getOffStops(boarded).isNotEmpty
        ? () => _getOff(detail!, branch, boarded, (placed?.vehicle ?? vehicle)?.destination ?? run?.destination)
        : null;
    // Its journey looked for, or the line's vehicles
    final waiting = vehicle == null && run == null && (runAsync.isLoading && !runAsync.hasError || !(vehiclesAsync.hasValue || vehiclesAsync.hasError));

    final overlay = detail == null || line == null
        ? MapOverlay.empty
        : _overlay(context, detail, line, branch, run, ride, placed, track, now, settled: !waiting);
    return PopScope(
      // Back while following: following stops, the vehicle's page stays
      canPop: !_following,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _following) {
          _setFollowing(false);
        }
      },
      child: MapOverlayScope(
        overlay: overlay,
        child: line == null
            // Opened from a link: the line's detail first
            ? AsyncView(
                value: detailAsync,
                page: true,
                onRetry: () => ref.invalidate(lineDetailProvider(widget.lineId)),
                data: (_) => const SizedBox.shrink(),
              )
            : _following && !_allStops && placed != null
                ? _followContent(context, line, placed, ride, fetched?.fetchedAt, now)
                : _content(context, line, run, placed?.vehicle ?? vehicle, ride, color, now, waiting: waiting, placed: placed != null, getOff: getOff),
      ),
    );
  }

  /// "Me prévenir de descendre": the stop chosen among its next ones, then GO on board to it (after asking, when GO
  /// follows another trip)
  Future<void> _getOff(LineDetail detail, LineBranch branch, RideData ride, String? destination) async {
    final alighting = await chooseGetOff(context, ride: ride);
    if (alighting == null || !mounted) {
      return;
    }
    final journey = getOffJourney(
        detail: detail, branch: branch, path: _pathOf(branch), ride: ride, alighting: alighting, destination: destination, now: DateTime.now());
    if (journey == null || ref.read(goControllerProvider) != null && !await confirmGoReplace(context) || !mounted) {
      return;
    }
    HapticFeedback.lightImpact();
    ref.read(goControllerProvider.notifier).startAboard(journey);
    context.push(Routes.go);
  }

  /// The vehicle of [vehicles] expected at the stop the page was opened from about when its departure was (within
  /// 3 min, the closest, to the departure's destination when it says one): a departure without planned time (the
  /// RATP's buses) that the backend doesn't match to a journey. As the stop's page says where its next bus is
  Vehicle? _dueAtStop(List<Vehicle> vehicles) {
    final (at, time) = (widget.at, widget.aimed);
    if (at == null || time == null) {
      return null;
    }
    Vehicle? best;
    var bestGap = 181;
    for (final vehicle in vehicles) {
      if (widget.towards != null && vehicle.destination != null && vehicle.destination != widget.towards) {
        continue;
      }
      for (final call in vehicle.calls) {
        final gap = call.expectedAt.difference(time).inSeconds.abs();
        if (call.stopId == at && gap < bestGap) {
          best = vehicle;
          bestGap = gap;
        }
      }
    }
    return best;
  }

  /// Its branch from where it starts to where it ends, the part it ran faded, the rest of the branch as faint as the
  /// line's other ones; its stops, those served faded; the vehicle selected with its callout. Framed once
  /// on the vehicle and its next stops (as far as the user's stop when it comes soon)
  MapOverlay _overlay(
    BuildContext context,
    LineDetail detail,
    LineSummary line,
    LineBranch? branch,
    VehicleRun? run,
    RideData ride,
    ({Vehicle vehicle, double progress})? placed,
    VehicleTrack? track,
    DateTime now, {
    required bool settled,
  }) {
    final color = parseHexColor(line.color, Colors.grey);
    final where = <String, StopRef>{
      for (final direction in detail.directions)
        for (final branch in direction.branches)
          for (final stop in branch.stops) stop.id: stop,
    };
    final path = branch == null ? null : _pathOf(branch);
    final along = placed == null || path == null ? null : track?.alongAt(now) ?? path.alongOf(placed.vehicle, placed.progress)?.along;
    final place = placed == null || path == null ? null : track?.placeAt(now) ?? path.place(placed.vehicle, placed.progress);
    final others = [
      for (final direction in detail.directions)
        for (final other in direction.branches)
          if (other != branch && (placed == null || direction == detail.directions[placed.vehicle.direction])) other,
    ];
    // The part of the branch it runs: from its first stop when known (those it served, else it hasn't left), to its last
    final runs = branch == null
        ? null
        : rideOnBranch(
            branch.stops,
            ride,
            fromStart: (run?.past.isNotEmpty ?? false) || placed == null || placed.vehicle.fromStopId == null,
            destination: placed?.vehicle.destination ?? run?.destination,
          );
    final length = path?.line.length ?? 0;
    var starts = runs == null || runs.first <= 0 ? 0.0 : path!.stopAlongs[runs.first];
    var ends = runs == null || branch == null || runs.last >= branch.stops.length - 1 ? length : path!.stopAlongs[runs.last];
    if (along != null) {
      starts = math.min(starts, along);
      ends = math.max(ends, along);
    }
    final done = along == null ? const <LatLng>[] : path!.between(starts, along);
    final ahead = path?.between(along ?? starts, ends) ?? const <LatLng>[];
    // What the map draws faint: the line's other branches, its own before and after its ride
    final faint = [
      for (final other in others) _pathOf(other).line.points,
      if (path != null) ...[path.between(0, starts), path.between(ends, length)],
    ].where((points) => points.length >= 2).toList();
    final atStop = placed != null && isAtStop(placed.vehicle, placed.progress);

    if (_fit == null && settled && (place != null || placed == null)) {
      final next = [
        for (final stop in ride.stops.skip(ride.firstAhead))
          if (where[stop.stopId] case final ref?) LatLng(ref.lat, ref.lon),
      ];
      // Its next stops, on to the user's when it is close
      final origin = ride.stops.indexWhere((stop) => stop.stopId == widget.at && !stop.served) - ride.firstAhead;
      final count = origin >= 0 && origin < 6 ? math.max(3, origin + 1) : 3;
      final fit = [if (place != null) place.point, ...next.take(count)];
      if (fit.isNotEmpty) {
        _fit = fit;
      }
    }
    final fontFamily = Theme.of(context).textTheme.bodyMedium?.fontFamily;
    final overlay = MapOverlay(
      paths: [
        if (faint.isNotEmpty)
          MapPath(
            points: faint.first,
            parts: faint.sublist(1),
            color: color.withValues(alpha: 0.25),
            width: 4,
          ),
        if (done.length >= 2) MapPath(points: done, color: color.withValues(alpha: 0.45), width: 6),
        if (ahead.length >= 2) MapPath(points: ahead, color: color, width: 7),
      ],
      pins: [
        // Its branch's stops, those it served faded like the part it ran, those off its ride fainter (else, not placed on a branch, its ride's)
        if (branch != null && path != null)
          for (final (index, stop) in branch.stops.indexed)
            _stopPin(
              context,
              stop,
              color,
              served: along != null && path.stopAlongs[index] < along - 30,
              off: index < runs!.first || index > runs.last,
            )
        else
          for (final stop in ride.stops)
            if (where[stop.stopId] case final ref?) _stopPin(context, ref, color, served: stop.served),
        if (placed != null && place != null) ...[
          MapPin(
            point: place.point,
            color: color,
            rotation: place.heading,
            label: vehicleLabel(placed.vehicle, now, line.mode),
            childSize: Size.square(VehicleCapsule.boxSize(selected: true)),
            image: VehicleCapsule.imageName(line, atStop: atStop, selected: true),
            motion: track,
            child: VehicleCapsule(line: line, atStop: atStop, selected: true),
          ),
          vehicleCalloutPin(placed.vehicle, now, line.mode, atStop: atStop, at: place.point, motion: track, fontFamily: fontFamily),
        ],
      ],
      fit: _fit ?? const [],
    );
    if (!_following || place == null) {
      return overlay;
    }
    // The vehicle and its next stop: in the middle between them, as far out as the stretch they are on is long (wider
    // for a train than for a bus); "Recentrer" with its pictogram
    final stretch = path!.alongOf(placed!.vehicle, placed.progress);
    final next = stretch == null ? place.point : path.line.pointAt(stretch.to);
    final size = MediaQuery.sizeOf(context);
    return overlay.withFollow(MapFollow.overhead(
      LatLng((place.point.latitude + next.latitude) / 2, (place.point.longitude + next.longitude) / 2),
      zoom: followZoom(
        stretch == null ? 0 : stretch.to - stretch.from,
        place.point.latitude,
        pixels: math.min(size.width, size.height * 0.5) * 0.6,
        mode: line.mode,
      ),
      icon: modeIcon(line.mode),
      // The camera goes with it between two overlays, halfway to its next stop
      motion: track == null ? null : HalfwayTo(track, next),
    ));
  }

  /// Its departure from the stop the user comes from, to be told of it in a notification ("Me notifier", the departure
  /// followed without a journey: [DepartureFollowController]); null without such a stop ahead of it
  FollowedDeparture? _notifiable(LineSummary line, VehicleRun? run, Vehicle? vehicle, RideData ride) {
    final at = widget.at;
    final stop = at == null ? null : ride.stops.skip(ride.firstAhead).where((stop) => stop.stopId == at).firstOrNull;
    final time = stop?.time;
    if (stop == null || time == null) {
      return null;
    }
    return FollowedDeparture(
      stopAreaId: at!,
      stopName: stop.name,
      line: line,
      // As the stop's departures name it: found again among them at each of their refreshes
      destination: widget.towards ?? vehicle?.destination ?? run?.destination ?? '',
      departure: Departure(
        time: time,
        aimedTime: stop.planned ?? time,
        realtime: !stop.estimated,
        platform: stop.platform,
        trainNumber: run?.trainNumber ?? widget.trainNumber,
      ),
    );
  }

  MapPin _stopPin(BuildContext context, StopRef stop, Color color, {required bool served, bool off = false}) => MapPin(
        point: LatLng(stop.lat, stop.lon),
        color: color,
        size: stop.id == widget.at ? 12 : 8,
        opacity: off ? 0.25 : served ? 0.45 : 1,
        label: stop.name,
        onTap: () => context.push(Routes.stop(stop.id)),
      );

  Widget _content(
    BuildContext context,
    LineSummary line,
    VehicleRun? run,
    Vehicle? vehicle,
    RideData ride,
    Color color,
    DateTime now, {
    required bool waiting,
    required bool placed,
    VoidCallback? getOff,
  }) {
    final theme = Theme.of(context);
    final mode = line.mode;
    // (still named, the server out of reach: opened from the line, its address has no destination)
    final title = vehicleTitle(
      missionOf([vehicle?.name, run?.name, _latest?.name]),
      vehicle?.destination ?? run?.destination ?? widget.towards ?? _latest?.destination,
      line: line,
    );
    // Its delay as its next stop's clocks differ (the app's one rule)
    final next = ride.firstAhead < ride.stops.length ? ride.stops[ride.firstAhead] : null;
    final delay = switch ((vehicle?.delaySeconds, vehicle?.expectedAt, next?.time, next?.planned)) {
      (final seconds?, final at?, _, _) => movedMinutes(at, at.subtract(Duration(seconds: seconds))),
      (_, _, final time?, final planned?) => movedMinutes(time, planned),
      _ => 0,
    };
    // A short train, its platform at the user's stop, where and when it left its last stop
    final origin = ride.stops.skip(ride.firstAhead).where((stop) => stop.stopId == widget.at).firstOrNull;
    final details = [
      if ((vehicle?.trainLength ?? run?.trainLength) == TrainLength.short) context.l10n.shortTrain,
      if ((origin?.name, platformLabel(line, origin?.platform)) case (final stop?, final platform?))
        context.l10n.vehiclePlatformAt(platform, stop),
      ?vehicleLeft(ride, vehicle),
    ].join(' · ');
    final notFound = vehicle == null && run == null && !waiting;
    // Not asked rather than not followed: offline, the server down
    final failure = notFound ? ref.watch(shownVehicleRunProvider(_query)).error : null;

    return ListView(
      controller: PanelScrollScope.of(context),
      padding: const EdgeInsets.fromLTRB(4, 0, 16, 24),
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const PageBackButton(),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Row(
                  children: [
                    LineBadge(line, size: 32),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Semantics(
                            header: true,
                            child: Text(
                              title,
                              style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600),
                            ),
                          ),
                          Row(
                            children: [
                              if (title != line.label) ...[
                                Flexible(child: Text(line.label, style: theme.textTheme.bodySmall, overflow: TextOverflow.ellipsis)),
                                if (delay != 0) const SizedBox(width: 8),
                              ],
                              if (delay != 0) ...[
                                Flexible(child: _DelayLabel(delay)),
                              ],
                            ],
                          ),
                          if (details.isNotEmpty)
                            Text(
                              '${details[0].toUpperCase()}${details.substring(1)}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.bodySmall?.copyWith(color: context.colors.muted),
                            ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 12, 0, 4),
          child: _Actions(
            getOff: getOff,
            following: _following,
            // Followed only once it is on the map
            onFollow: placed ? () => _setFollowing(true) : null,
            onStopFollowing: () => _setFollowing(false),
            notify: notFound ? null : _notifiable(line, run, vehicle, ride),
            // The line opened with where the user is: the stop, the vehicle's direction, the vehicle put forward
            onLine: () => context.push(Routes.line(
              line.id,
              at: widget.at,
              direction: vehicle?.direction,
              towards: vehicle == null ? widget.towards : null,
              vehicle: vehicle?.id,
            )),
          ),
        ),
        if (vehicle?.stale ?? false)
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 0, 0),
            child: Text(context.l10n.vehicleStale, style: theme.textTheme.bodySmall?.copyWith(color: context.colors.muted)),
          ),
        const SizedBox(height: 8),
        if (waiting)
          const Padding(padding: EdgeInsets.all(24), child: Center(child: CircularProgressIndicator()))
        else if (failure != null)
          ErrorMessage(
            message: failure.toString(),
            error: failure,
            onRetry: () {
              ref.invalidate(vehicleRunProvider(_query));
              ref.invalidate(lineVehiclesProvider(widget.lineId));
            },
          )
        else if (notFound)
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 12, 0, 0),
            child: Text(context.l10n.vehicleRunNotFoundOf(_modeWord(mode)), style: theme.textTheme.bodyMedium),
          )
        else if (ride.stops.isEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 12, 0, 0),
            child: Text(context.l10n.nextStopsUnavailable, style: theme.textTheme.bodyMedium),
          )
        else ...[
          VehicleRide(
            ride: ride,
            color: color,
            mode: mode,
            now: now,
            origin: widget.at,
            marker: vehicleOnRail(line, atStop: ride.standing),
            markerLabel: vehicle == null ? null : rideMarkerLabel(vehicle, now, mode),
            openAtPosition: true,
            onStopTap: (stopId) => context.push(Routes.stop(stopId)),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 0, 0),
            child: Text(
              context.l10n.vehicleTimesNotice,
              style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
            ),
          ),
        ],
      ],
    );
  }

  /// Followed: its card alone, the sheet lowered to it (the map above keeping the vehicle in view)
  Widget _followContent(
    BuildContext context,
    LineSummary line,
    ({Vehicle vehicle, double progress}) placed,
    RideData ride,
    DateTime? fetchedAt,
    DateTime now,
  ) {
    return ListView(
      controller: PanelScrollScope.of(context),
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
      children: [
        SizeReporter(
          onSize: (size) {
            if (!mounted || !_following) {
              return;
            }
            PanelSheetScope.fitContent(context, size.height + 4 + 16 + MediaQuery.paddingOf(context).bottom, reset: _newFollow);
            _newFollow = false;
          },
          child: VehicleFollowCard(
            line: line,
            vehicle: placed.vehicle,
            atStop: isAtStop(placed.vehicle, placed.progress),
            now: now,
            fetchedAt: fetchedAt,
            ride: ride,
            origin: widget.at,
            onStops: () {
              setState(() => _allStops = true);
              PanelSheetScope.unfit(context);
            },
            onStop: () => _setFollowing(false),
          ),
        ),
      ],
    );
  }
}

/// The zoom showing a stretch of [meters] (at least 250 m) at [latitude] within [pixels], by halves: the same all along
/// a stretch; never closer than a street around a bus, further for the metro and a train
double followZoom(double meters, double latitude, {required double pixels, required TransportMode mode}) {
  final zoom = math.log(40075016.686 * math.cos(latitude * math.pi / 180) * pixels / (512 * math.max(meters, 250))) / math.ln2;
  final closest = switch (mode) {
    TransportMode.bus || TransportMode.noctilien => 16.5,
    TransportMode.tram || TransportMode.metro => 16.0,
    _ => 15.0,
  };
  return ((zoom * 2).floorToDouble() / 2).clamp(11.0, closest);
}

/// The pictogram of a vehicle of [mode]
IconData modeIcon(TransportMode mode) => switch (mode) {
      TransportMode.metro => Icons.subway,
      TransportMode.tram => Icons.tram,
      TransportMode.bus || TransportMode.noctilien => Icons.directions_bus,
      _ => Icons.train,
    };

/// What can be done with a vehicle, the same wherever it was opened from: follow it on the map (stop following it once
/// it is), be notified of its departure from the user's stop, its line; in it ("Je suis à bord"), be told when to get
/// off, first
class _Actions extends ConsumerWidget {
  const _Actions({
    this.getOff,
    required this.following,
    required this.onFollow,
    required this.onStopFollowing,
    required this.notify,
    required this.onLine,
  });

  /// "Me prévenir de descendre", null when not in it
  final VoidCallback? getOff;
  final bool following;
  final VoidCallback? onFollow;
  final VoidCallback onStopFollowing;

  /// Its departure from the user's stop, null without one
  final FollowedDeparture? notify;
  final VoidCallback onLine;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final notify = this.notify;
    final followed = ref.watch(departureFollowProvider);
    final notified = notify != null && followed != null && sameFollowedDeparture(followed, notify);
    final canNotify = notify != null && ref.watch(departureFollowAvailableProvider) && !notify.departure.cancelled;
    // GO's journey has the one live notification
    final goRunning = ref.watch(goControllerProvider.select((state) => state != null));
    final notificationsOff = (notified || canNotify) && ref.watch(goSystemIssueProvider).value == GoSystemIssue.notificationsOff;
    // Side by side, as wide as their words (the theme's filled buttons take the whole width)
    const compact = ButtonStyle(minimumSize: WidgetStatePropertyAll(Size(0, 40)));
    final buttons = Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        if (getOff != null) FilledButton.icon(style: compact, icon: const Icon(Icons.alarm), label: Text(l10n.onBoardGetOff), onPressed: getOff),
        if (following)
          FilledButton.tonalIcon(style: compact, icon: const Icon(Icons.location_disabled), label: Text(l10n.vehicleFollowStop), onPressed: onStopFollowing)
        // One green action: getting off's, when it is there
        else if (onFollow != null && getOff != null)
          OutlinedButton.icon(style: compact, icon: const Icon(Icons.my_location), label: Text(l10n.vehicleFollow), onPressed: onFollow)
        else if (onFollow != null)
          FilledButton.tonalIcon(style: compact, icon: const Icon(Icons.my_location), label: Text(l10n.vehicleFollow), onPressed: onFollow),
        if (notified)
          OutlinedButton.icon(
            style: compact,
            icon: const Icon(Icons.notifications_off_outlined),
            label: Text(l10n.vehicleNotifyStop),
            onPressed: ref.read(departureFollowProvider.notifier).stop,
          )
        else if (canNotify)
          OutlinedButton.icon(
            style: compact,
            icon: const Icon(Icons.notifications_none),
            label: Text(l10n.vehicleNotify),
            onPressed: goRunning
                ? null
                : () {
                    HapticFeedback.lightImpact();
                    ref.read(departureFollowProvider.notifier).follow(notify);
                  },
          ),
        OutlinedButton.icon(style: compact, icon: const Icon(Icons.route), label: Text(l10n.vehicleLine), onPressed: onLine),
      ],
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        buttons,
        if (canNotify && !notified && goRunning)
          Padding(padding: const EdgeInsets.only(top: 8), child: NoticeLine(icon: Icons.info_outline, text: l10n.followGoRunning)),
        // Nothing would show in the notifications: said before and after, one tap from where it is fixed
        if (notificationsOff)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: InkWell(
              onTap: () async {
                await ref.read(goSystemChecksProvider).fix(GoSystemIssue.notificationsOff);
                ref.invalidate(goSystemIssueProvider);
              },
              child: NoticeLine(icon: Icons.notifications_off_outlined, text: l10n.followNotificationsOffLong),
            ),
          ),
      ],
    );
  }
}

/// The kind of vehicle, for the texts that name it
String _modeWord(TransportMode mode) => switch (mode) {
      TransportMode.metro => 'metro',
      TransportMode.tram => 'tram',
      TransportMode.bus || TransportMode.noctilien => 'bus',
      _ => 'train',
    };

/// `3 min de retard` or `2 min d'avance`, in words (a sign beside a time reads as a sum to make), from [shownOffset] off
class _DelayLabel extends StatelessWidget {
  const _DelayLabel(this.minutes);

  /// Late above 0, early below ([movedMinutes])
  final int minutes;

  @override
  Widget build(BuildContext context) {
    return Text(
      minutes > 0 ? context.l10n.goMinutesLate(minutes) : context.l10n.goMinutesEarly(-minutes),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(color: RetimedClock.colorOf(context, minutes), fontWeight: FontWeight.w600, fontSize: 12),
    );
  }
}
