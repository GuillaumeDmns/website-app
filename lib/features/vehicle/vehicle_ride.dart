import 'dart:math' as math;

import 'package:flutter/rendering.dart' show RenderAbstractViewport;
import 'package:material_ui/material_ui.dart';

import '../../app/theme.dart';
import '../../core/api/models.dart';
import '../../core/utils/time_format.dart';
import '../../core/widgets/departure_time.dart';
import '../../core/widgets/ui.dart';
import '../../l10n/l10n.dart';
import '../journey/journey_labels.dart';
import '../lines/line_vehicles.dart';

/// A stop of a vehicle's ride, as [VehicleRide] shows it
@immutable
class RideStop {
  const RideStop({
    required this.stopId,
    required this.name,
    this.time,
    this.planned,
    this.platform,
    this.served = false,
    this.measured = false,
    this.estimated = false,
  });

  final String stopId;
  final String name;

  /// When the vehicle is (or was) there: measured or expected; null when unknown
  final DateTime? time;

  /// When it was planned there, struck through beside [time] when the real time moved it ([RetimedClock])
  final DateTime? planned;
  final String? platform;

  /// Already served (or passed, as far as its times say)
  final bool served;

  /// Served, its time measured by the real time (not only expected)
  final bool measured;

  /// Ahead, its time estimated from the line's usual rides (the real time doesn't give that stop yet)
  final bool estimated;

  @override
  bool operator ==(Object other) =>
      other is RideStop &&
      other.stopId == stopId &&
      other.name == name &&
      other.time == time &&
      other.planned == planned &&
      other.platform == platform &&
      other.served == served &&
      other.measured == measured &&
      other.estimated == estimated;

  @override
  int get hashCode => Object.hash(stopId, name, time, planned, platform, served, measured, estimated);
}

/// A vehicle's ride: its stops in order, and where it is among them
@immutable
class RideData {
  const RideData({required this.stops, this.at});

  final List<RideStop> stops;

  /// Where the vehicle is, counted in stops: `3` standing at `stops[3]`, `2.4` between `stops[2]` and `stops[3]`, 40 %
  /// of the way; below 0 on its way to the first one; null when it isn't placed (not left yet, not in the real time)
  final double? at;

  /// The vehicle stands at a stop
  bool get standing => at != null && at! >= 0 && at! == at!.roundToDouble();

  /// The first stop ahead of the vehicle (where it stands, or the next one): the served ones before it
  int get firstAhead {
    final index = stops.indexWhere((stop) => !stop.served);
    return index < 0 ? stops.length : index;
  }
}

/// [vehicle]'s ride from what is known of it: the stops its journey served ([run]'s past, measured or expected), then
/// its next ones (its live calls when placed, moved along to [now], else [run]'s), and where it is ([progress] between
/// the stop it left and the next one, [VehicleRide]'s `at`). The stops of [run]'s next ones the vehicle has passed
/// since (the run is fetched every minute, the vehicle moved every second) are served.
RideData rideOf({VehicleRun? run, Vehicle? vehicle, double? progress, required TransportMode mode, required DateTime now}) {
  final served = <RideStop>[
    for (final call in run?.past ?? const <PastCall>[])
      RideStop(
        stopId: call.stopId,
        name: call.stopName ?? call.stopId,
        time: call.time,
        planned: call.departure != null ? call.aimedDeparture : call.aimedArrival,
        platform: call.platform,
        served: true,
        measured: call.measured,
      ),
  ];
  RideStop ahead(VehicleCall call, {bool served = false}) => RideStop(
        stopId: call.stopId,
        name: call.stopName ?? call.stopId,
        time: call.expectedAt,
        planned: switch (call.delaySeconds) {
          final delay? => call.expectedAt.subtract(Duration(seconds: delay)),
          null => null,
        },
        platform: call.platform,
        served: served,
        estimated: call.estimated,
      );

  final List<VehicleCall> calls;
  if (vehicle != null && vehicle.calls.isNotEmpty) {
    calls = vehicle.calls;
    // The run's next stops before where the vehicle goes now: passed since it was fetched
    final next = run?.next ?? const <VehicleCall>[];
    final reached = next.indexWhere((call) => call.stopId == calls.first.stopId);
    for (final call in next.take(math.max(0, reached))) {
      served.add(ahead(call, served: true));
    }
  } else {
    // Not placed: the stops it has left as their times say
    final next = run?.next ?? const <VehicleCall>[];
    final gone = next.indexWhere((call) => (call.departureAt ?? call.expectedAt.add(standingTime(mode))).isAfter(now));
    final split = gone < 0 ? next.length : gone;
    for (final call in next.take(split)) {
      served.add(ahead(call, served: true));
    }
    calls = next.sublist(split);
  }
  // A stop the run says served where the vehicle stands still: ahead, not left yet
  if (calls.isNotEmpty && served.isNotEmpty && served.last.stopId == calls.first.stopId) {
    served.removeLast();
  }
  final stops = [...served, for (final call in calls) ahead(call)];
  double? at;
  if (vehicle != null && calls.isNotEmpty) {
    final share = progress ?? vehicle.progress;
    at = isAtStop(vehicle, share) ? served.length.toDouble() : served.length - 1 + share.clamp(0.0, 0.999);
  }
  return RideData(stops: stops, at: at);
}

/// The branch a vehicle's ride is drawn on: the one serving most of its stops, those it served ([run]'s past) included.
/// The backend places a [vehicle] from its next stops only: past the junction of two branches it can't tell which one
/// it comes from (a RER A from Chessy put on the branch from Boissy). Placed, it is among its direction's branches that
/// serve its next stop, the backend's own unless another serves more; null when no branch serves any of its stops.
LineBranch? rideBranch(LineDetail detail, Vehicle? vehicle, VehicleRun? run) {
  final next = vehicle != null && vehicle.calls.isNotEmpty ? vehicle.calls : run?.next ?? const <VehicleCall>[];
  final ids = {for (final call in run?.past ?? const <PastCall>[]) call.stopId, for (final call in next) call.stopId};
  int served(LineBranch branch) => {for (final stop in branch.stops) stop.id}.intersection(ids).length;

  final direction = vehicle == null ? null : detail.directions.elementAtOrNull(vehicle.direction);
  final own = vehicle == null ? null : direction?.branches.elementAtOrNull(vehicle.branch);
  var best = own;
  var most = own == null ? 0 : served(own);
  final candidates = own == null
      ? [for (final direction in detail.directions) ...direction.branches]
      : direction!.branches.where((branch) => branch.stops.any((stop) => stop.id == vehicle!.toStopId));
  for (final branch in candidates) {
    final count = served(branch);
    if (count > most) {
      best = branch;
      most = count;
    }
  }
  return best;
}

/// The part of a branch ([stops]) that [ride] runs, as indexes of its first and last stops there: the branch is the whole
/// pattern short turns are merged into (a RER B for Denfert-Rochereau is on the one to the airport).
///
/// - It starts at the ride's first stop on the branch when the ride is known from its start ([fromStart]), else at the
///   branch's.
/// - It ends at the stop named as its [destination], from its last known one on; at the branch's end when there is none
///   (the real time may stop before the terminus, and some destinations are no stop's name).
({int first, int last}) rideOnBranch(List<StopRef> stops, RideData ride, {required bool fromStart, String? destination}) {
  final ids = [for (final stop in stops) stop.id];
  final known = [for (final stop in ride.stops) if (ids.contains(stop.stopId)) stop];
  if (known.isEmpty) {
    return (first: 0, last: stops.length - 1);
  }
  final first = fromStart ? ids.indexOf(known.first.stopId) : 0;
  final reached = ids.indexOf(known.last.stopId, first);
  if (reached < 0) {
    return (first: 0, last: stops.length - 1);
  }
  // Its last stop as the real time names it, or as the line does
  final ends = known.last.name == destination ? reached : stops.indexWhere((stop) => stop.name == destination, reached);
  return (first: first, last: ends < 0 ? stops.length - 1 : ends);
}

/// [line]'s vehicle on a ride's rail: its capsule pointing down the rail, the way it goes
Widget vehicleOnRail(LineSummary line, {bool atStop = false}) =>
    RotatedBox(quarterTurns: 2, child: VehicleCapsule(line: line, atStop: atStop, scale: 0.62));

/// What the vehicle's row says on its way: `En route · Bécon les Bruyères dans 2 min`
String rideMarkerLabel(Vehicle vehicle, DateTime now, TransportMode mode) {
  final seconds = vehicle.expectedAt.difference(now).inSeconds;
  final when = seconds < 3600 ? currentL10n.inMinutes(math.max(1, (seconds / 60).ceil())) : formatClock(vehicle.expectedAt);
  return currentL10n.rideOnTheWay(vehicle.toStopName ?? '', when);
}

/// `PEBU · Paris Saint-Lazare`: its mission (a train's) and where it goes; `Vers Nation` without one. A train's number
/// (the real time gives it in place of the mission at times: `135334`) is no mission. Where it goes not known (a link
/// opened, a feed not saying it), its mission alone, else its [line]'s name
String vehicleTitle(String? name, String? destination, {LineSummary? line}) {
  final mission = missionOf([name]);
  if (destination == null || destination.isEmpty) {
    return mission ?? line?.label ?? '';
  }
  return mission == null ? currentL10n.towards(destination) : '$mission · $destination';
}

/// The first of [names] that is a mission (`POPI`), not a train's number
String? missionOf(List<String?> names) =>
    names.where((name) => name != null && name.isNotEmpty && int.tryParse(name) == null).firstOrNull;

/// `a quitté La Défense à 17:51`: the last stop [ride] served and when the vehicle left it, as measured by the real time
/// (its own `leftAt`, else the stop's measured time); null when not measured
String? vehicleLeft(RideData ride, Vehicle? vehicle) {
  final last = ride.firstAhead > 0 ? ride.stops[ride.firstAhead - 1] : null;
  if (last == null) {
    return vehicle?.leftAt == null ? null : currentL10n.vehicleLeftAt(formatClock(vehicle!.leftAt!));
  }
  final time = (vehicle?.fromStopId == last.stopId ? vehicle?.leftAt : null) ?? (last.measured ? last.time : null);
  return time == null ? null : currentL10n.vehicleLeftFrom(last.name, formatClock(time));
}

/// The ride of a vehicle down a rail of its line's color (the audit's mock-up A, from GO's card on board): every stop
/// at once, those served faded with the rail above the vehicle, the vehicle on the rail where it is (on its own row
/// between the stop it left and the next one, or over the stop it stands at), the stop the user comes from ([origin])
/// in bold. The same everywhere a vehicle is shown: its page, a stop's departure, GO on board, the follow card.
///
/// - [marker] is what stands for the vehicle on the rail (its [VehicleCapsule] turned the way it goes, or GO's user
///   dot), [markerLabel] what its row says (`En route · Bécon dans 1 min`).
/// - [window]: only that many stops around the vehicle (the stop left, where it goes, the next one), the others told
///   by a line under them; null for every stop.
/// - [openAtPosition]: in a scrolling page, scrolled once so that the vehicle shows with a few stops above it (a long
///   ride served for long would push what is ahead under the page's fold).
/// - [placeMarker]: between two stops, the marker at its share of the way from one stop's dot to the next one's
///   (GO's user dot, where the GPS or the clock puts them), rather than midway.
/// - [tags]: a tag after a stop's name, by its index in [RideData.stops] (GO: "Prochain", "Descendez").
/// - [onStopTap] opens a stop.
class VehicleRide extends StatefulWidget {
  const VehicleRide({
    super.key,
    required this.ride,
    required this.color,
    required this.mode,
    required this.now,
    this.origin,
    this.marker,
    this.markerLabel,
    this.window,
    this.openAtPosition = false,
    this.placeMarker = false,
    this.tags = const {},
    this.onStopTap,
  });

  final RideData ride;
  final Color color;
  final TransportMode mode;
  final DateTime now;

  /// The stop the user comes from (a stop's departure, the stop a line was opened from)
  final String? origin;
  final Widget? marker;
  final String? markerLabel;
  final int? window;
  final bool openAtPosition;
  final bool placeMarker;
  final Map<int, Widget> tags;
  final ValueChanged<String>? onStopTap;

  /// A stop's row, the vehicle's own row
  static const rowHeight = 48.0;
  static const markerRowHeight = 36.0;
  static const _railWidth = 28.0;

  @override
  State<VehicleRide> createState() => _VehicleRideState();
}

class _VehicleRideState extends State<VehicleRide> {
  final _position = GlobalKey();
  bool _opened = false;

  @override
  Widget build(BuildContext context) {
    final ride = widget.ride;
    final stops = ride.stops;
    final at = ride.at;
    if (stops.isEmpty) {
      return const SizedBox.shrink();
    }
    final standing = ride.standing;
    // The row the vehicle runs on: before the stop it goes to
    final runningTo = at == null || standing ? null : (at < 0 ? 0 : at.floor() + 1);
    var shown = [for (var i = 0; i < stops.length; i++) i];
    if (widget.window case final window?) {
      // Around the vehicle: the stop it left, then on; without it, the first stops ahead
      final first = at == null ? ride.firstAhead : (standing ? at.toInt() - 1 : at.floor());
      final start = first.clamp(0, math.max(0, stops.length - window)).toInt();
      shown = [for (var i = start; i < math.min(stops.length, start + window); i++) i];
    }
    final hidden = stops.length - 1 - shown.last;
    final retimed = [for (final i in shown) stops[i]].any(
      (stop) => stop.time != null && stop.planned != null && RetimedClock.moved(stop.time!, stop.planned) != 0,
    );
    final timeWidth = retimed ? 112.0 : 72.0;
    // The stop the user comes from: its first passage ahead, else its last one served
    var origin = stops.indexWhere((stop) => stop.stopId == widget.origin && !stop.served);
    if (origin < 0) {
      origin = stops.lastIndexWhere((stop) => stop.stopId == widget.origin);
    }
    // Where the rail fades: the vehicle, else (not placed) between the last stop served and the first ahead
    final reached = at ?? ride.firstAhead - 0.5;
    bool done(int i) => stops[i].served || i < reached;
    final marker = widget.marker;

    final rows = <Widget>[];
    for (final (row, i) in shown.indexed) {
      if (i == runningTo) {
        // Placed: moved from the middle of its row by its share of the way between the dots above and below it
        var shift = 0.0;
        if (widget.placeMarker && at != null && at >= 0 && row > 0) {
          final share = at - at.floor();
          final above = _stopRowHeight(context, stops[shown[row - 1]], origin: shown[row - 1] == origin) / 2;
          final below = _stopRowHeight(context, stops[i], origin: i == origin) / 2;
          final middle = scaledHeight(context, VehicleRide.markerRowHeight) / 2;
          shift = share * (above + 2 * middle + below) - above - middle;
        }
        rows.add(_MarkerRow(
          key: _position,
          timeWidth: timeWidth,
          color: widget.color,
          // From the top of the list when nothing is shown above it
          fromTop: row > 0,
          marker: marker,
          markerShift: shift,
          label: widget.markerLabel,
        ));
      }
      final stop = stops[i];
      final standingHere = standing && at!.toInt() == i;
      rows.add(KeyedSubtree(
        key: standingHere ? _position : null,
        child: _StopRow(
          stop: stop,
          now: widget.now,
          mode: widget.mode,
          color: widget.color,
          timeWidth: timeWidth,
          faded: done(i),
          // The rail's two halves: faded where the vehicle has been
          topFaded: i <= reached,
          bottomFaded: done(i),
          first: row == 0 && i != runningTo,
          last: row == shown.length - 1,
          next: !stop.served && (i == ride.firstAhead),
          origin: i == origin,
          marker: standingHere ? marker : null,
          tag: widget.tags[i],
          onTap: widget.onStopTap == null ? null : () => widget.onStopTap!(stop.stopId),
        ),
      ));
    }
    if (widget.window != null && hidden > 0) {
      rows.add(Padding(
        padding: EdgeInsets.only(left: timeWidth + VehicleRide._railWidth + 8, top: 2),
        child: Text(
          context.l10n.rideMoreStops(hidden, stops.last.name),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: Theme.of(context).textTheme.bodySmall?.copyWith(color: context.colors.muted),
        ),
      ));
    }
    _openOnPosition(served: ride.firstAhead);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: rows);
  }

  /// Scrolled once to the vehicle when the stops served before would push it under the list's fold
  void _openOnPosition({required int served}) {
    if (_opened || !widget.openAtPosition || widget.window != null || widget.ride.at == null) {
      return;
    }
    _opened = true;
    if (served <= 2) {
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final target = _position.currentContext;
      final render = target?.findRenderObject();
      final scrollable = target == null ? null : Scrollable.maybeOf(target);
      final viewport = render == null ? null : RenderAbstractViewport.maybeOf(render);
      if (!mounted || render == null || scrollable == null || viewport == null) {
        return;
      }
      // Only when it is under the list's fold, then down to 80 % of its view: when it shows already, nothing moves (the
      // page's header and actions stay)
      final position = scrollable.position;
      if (viewport.getOffsetToReveal(render, 1).offset <= position.pixels) {
        return;
      }
      final reveal = viewport.getOffsetToReveal(render, 0.8).offset;
      if (reveal > position.pixels) {
        position.jumpTo(math.min(reveal, position.maxScrollExtent));
      }
    });
  }
}

/// A stop's row height, without the vehicle standing there: taller under a line saying it is the user's
double _stopRowHeight(BuildContext context, RideStop stop, {required bool origin}) =>
    scaledHeight(context, origin ? VehicleRide.rowHeight + 6 : VehicleRide.rowHeight);

/// The rail of one row: its top and bottom halves, each faded where the vehicle has been, none past the ends
class _Rail extends StatelessWidget {
  const _Rail({required this.color, required this.top, required this.bottom});

  /// Null: no rail there
  final double? top;
  final double? bottom;
  final Color color;

  @override
  Widget build(BuildContext context) => Column(
        children: [
          Expanded(child: Center(child: Container(width: 4, color: top == null ? null : color.withValues(alpha: top)))),
          Expanded(child: Center(child: Container(width: 4, color: bottom == null ? null : color.withValues(alpha: bottom)))),
        ],
      );
}

/// How faded the rail is where the vehicle has been
const _fadedRail = 0.35;

/// A stop: its time (measured, expected, or estimated in italics; the planned one struck through when moved), how
/// soon for the next ones, its dot on the rail, its name, its platform
class _StopRow extends StatelessWidget {
  const _StopRow({
    required this.stop,
    required this.now,
    required this.mode,
    required this.color,
    required this.timeWidth,
    required this.faded,
    required this.topFaded,
    required this.bottomFaded,
    required this.first,
    required this.last,
    required this.next,
    required this.origin,
    this.marker,
    this.tag,
    this.onTap,
  });

  final RideStop stop;
  final DateTime now;
  final TransportMode mode;
  final Color color;
  final double timeWidth;
  final bool faded;
  final bool topFaded;
  final bool bottomFaded;
  final bool first;
  final bool last;

  /// The first stop ahead of the vehicle
  final bool next;

  /// The stop the user comes from
  final bool origin;

  /// The vehicle standing here
  final Widget? marker;

  /// After the name ([VehicleRide.tags])
  final Widget? tag;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = context.colors;
    final muted = colors.muted;
    final time = stop.time;
    final seconds = time?.difference(now).inSeconds;
    // How soon, for the stops ahead within the hour
    final until = stop.served || seconds == null
        ? null
        : seconds <= 30
            ? atStopLabel(mode)
            : seconds < 3600
                // Rounded down, as the departure lists and GO's figures count them (F1)
                ? context.l10n.minutesShort(minutesLeft(Duration(seconds: seconds)))
                : null;
    final timeStyle = stop.served
        ? TextStyle(color: muted, fontStyle: stop.measured ? null : FontStyle.italic)
        : stop.estimated
            ? TextStyle(color: muted, fontStyle: FontStyle.italic)
            : TextStyle(fontWeight: next || origin ? FontWeight.w600 : FontWeight.w500);
    final nameStyle = TextStyle(
      color: faded ? muted : null,
      fontWeight: origin ? FontWeight.w600 : next ? FontWeight.w500 : FontWeight.w400,
    );
    final subtitle = [
      if (origin) mode.isRail ? context.l10n.rideYourStation : context.l10n.rideYourStop,
      if (marker != null) atStopLabel(mode),
    ].join(' · ');
    // Large text: the tag under the name, which it cut beside it (`Gare d…`); a stop saying something there keeps it beside
    final tagBelow = tag != null && subtitle.isEmpty && MediaQuery.textScalerOf(context).scale(1) >= 1.3;

    final row = SizedBox(
      // Taller with a larger text size, as much as its text
      height: scaledHeight(context, subtitle.isEmpty ? VehicleRide.rowHeight : VehicleRide.rowHeight + 6),
      child: Row(
        children: [
          SizedBox(
            width: timeWidth,
            child: Padding(
              padding: const EdgeInsets.only(left: 20),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (time != null)
                    FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: Alignment.centerLeft,
                      child: RetimedClock(time: time, planned: stop.planned, style: timeStyle),
                    ),
                  if (until != null)
                    FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: Alignment.centerLeft,
                      child: Text(
                        until,
                        maxLines: 1,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: stop.estimated ? muted : colors.live,
                          fontStyle: stop.estimated ? FontStyle.italic : null,
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
          SizedBox(
            width: VehicleRide._railWidth,
            child: Stack(
              alignment: Alignment.center,
              clipBehavior: Clip.none,
              children: [
                _Rail(
                  color: color,
                  top: first ? null : (topFaded ? _fadedRail : 1),
                  bottom: last ? null : (bottomFaded ? _fadedRail : 1),
                ),
                if (marker case final marker?)
                  OverflowBox(maxWidth: 48, maxHeight: 48, child: marker)
                else
                  Container(
                    width: origin ? 14 : 12,
                    height: origin ? 14 : 12,
                    decoration: BoxDecoration(
                      color: stop.served ? Color.lerp(colors.card, color, 0.35) : colors.card,
                      shape: BoxShape.circle,
                      border: Border.all(color: color.withValues(alpha: stop.served ? _fadedRail : 1), width: 3),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // Its row holds two lines of name when nothing is under it
                Text(stop.name, maxLines: subtitle.isEmpty && !tagBelow ? 2 : 1, overflow: TextOverflow.ellipsis, style: nameStyle),
                if (subtitle.isNotEmpty)
                  Text(
                    subtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall?.copyWith(color: marker != null ? colors.live : muted),
                  ),
                if (tagBelow) tag!,
              ],
            ),
          ),
          if (tag case final tag? when !tagBelow) Padding(padding: const EdgeInsets.only(left: 8), child: tag),
          if (stop.platform != null)
            Padding(
              padding: const EdgeInsets.only(right: 16, left: 8),
              child: Text(
                platformTitle(mode, stop.platform) ?? '',
                style: theme.textTheme.bodySmall?.copyWith(color: faded ? muted : null),
              ),
            )
          else
            const SizedBox(width: 16),
        ],
      ),
    );
    return onTap == null ? row : InkWell(onTap: onTap, child: row);
  }
}

/// The vehicle on its way between two stops: on the rail, what it does said beside it
class _MarkerRow extends StatelessWidget {
  const _MarkerRow({
    super.key,
    required this.timeWidth,
    required this.color,
    required this.fromTop,
    this.marker,
    this.markerShift = 0,
    this.label,
  });

  final double timeWidth;
  final Color color;

  /// A stop above it: the rail comes from it
  final bool fromTop;
  final Widget? marker;

  /// Down from the row's middle ([VehicleRide.placeMarker])
  final double markerShift;
  final String? label;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: scaledHeight(context, VehicleRide.markerRowHeight),
      child: Row(
        children: [
          SizedBox(width: timeWidth),
          SizedBox(
            width: VehicleRide._railWidth,
            child: Stack(
              alignment: Alignment.center,
              clipBehavior: Clip.none,
              children: [
                _Rail(color: color, top: fromTop ? _fadedRail : null, bottom: 1),
                if (marker case final marker?)
                  Transform.translate(offset: Offset(0, markerShift), child: OverflowBox(maxWidth: 48, maxHeight: 48, child: marker)),
              ],
            ),
          ),
          const SizedBox(width: 8),
          if (label case final label?)
            Expanded(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.bodySmall?.copyWith(color: context.colors.live, fontWeight: FontWeight.w600),
              ),
            ),
        ],
      ),
    );
  }
}
