import 'dart:collection';
import 'dart:math' as math;

import '../../core/api/models.dart';
import 'line_vehicles.dart';

/// A stretch of the line between two stops listed in the stop list, drawn on its own lane between their rows: from
/// [from] to [to] (the way the branches run it), the upper of the two rows [top], the lower one [bottom]. A [back] one
/// runs up the list: a loop coming back to a stop listed before.
class GraphEdge {
  GraphEdge({required this.from, required this.to, required this.top, required this.bottom, required this.weight, this.back = false});

  final String from;
  final String to;
  final int top;
  final int bottom;

  /// The trips running it, the busiest first on the lane of the stop they leave
  final int weight;
  final bool back;

  /// Its lane between its two rows, set by [lineGraph]
  int lane = 0;

  /// The stop at its upper row
  String get topStop => back ? to : from;

  @override
  String toString() => 'GraphEdge($from → $to, rows $top–$bottom, lane $lane)';
}

/// A row of the stop list: a stop on its [lane], the lanes [passing] by across it, the lanes coming into its dot from
/// the row's top ([fromTop]: its own lane straight, another one bending into it) and leaving it to the row's bottom
/// ([toBottom])
class GraphRow {
  GraphRow({
    required this.key,
    required this.stop,
    required this.lane,
    required this.passing,
    required this.fromTop,
    required this.toBottom,
    required this.terminus,
    required this.otherWayOnly,
    required this.gapBefore,
  });

  /// The stop's key in the graph ([GraphEdge.from], [LineGraph.rowOf]): its stop area's id, with its name when a
  /// branch stops at two quays of that stop area under different names ([graphKey])
  final String key;
  final StopRef stop;
  final int lane;
  final Set<int> passing;
  final Set<int> fromTop;
  final Set<int> toBottom;

  /// Where a branch starts or ends (a partial terminus too)
  final bool terminus;

  /// Only the other direction serves it (both ways: a bus taking other streets back)
  final bool otherWayOnly;

  /// The first stop of a part of the line sharing no stop with the parts listed before it
  final bool gapBefore;
}

/// The stop list as a graph laid out like `git log --graph`: every stop once, on one row; every stretch between two
/// stops on a lane, the busiest on the left; a lane is free again once its stretch has joined another
class LineGraph {
  LineGraph({required this.rows, required this.edges, required this.stops});

  final List<GraphRow> rows;
  final List<GraphEdge> edges;
  final Map<String, StopRef> stops;

  late final Map<String, int> rowOf = {for (final (index, row) in rows.indexed) row.key: index};

  /// The keys of the rows of each stop area, in the order of the rows: two when a branch stops at two of its quays
  late final Map<String, List<String>> keysOf = () {
    final keys = <String, List<String>>{};
    for (final row in rows) {
      (keys[row.stop.id] ??= []).add(row.key);
    }
    return keys;
  }();

  /// The first row of the stop area [stopId] (the vehicles' stops are stop areas)
  int? rowOfStop(String stopId) => switch (keysOf[stopId]) { final keys? => rowOf[keys.first], null => null };

  /// How many lanes it needs side by side
  late final int laneCount = rows.fold(
    rows.isEmpty ? 0 : 1,
    (count, row) => [count, row.lane + 1, for (final lane in {...row.passing, ...row.fromTop, ...row.toBottom}) lane + 1].reduce(math.max),
  );

  late final Map<String, List<GraphEdge>> _out = () {
    final out = <String, List<GraphEdge>>{};
    for (final edge in edges) {
      (out[edge.from] ??= []).add(edge);
    }
    return out;
  }();

  /// The stretches drawn from [from] to [to], in the way the branches run them; null when [to] can't be reached from
  /// [from]. With [through], only by stops it accepts (the vehicle's own path), when there is such a way.
  List<GraphEdge>? route(String from, String to, {bool Function(String stop)? through}) {
    List<GraphEdge>? search(bool Function(String stop)? accepts) {
      final reached = <String, GraphEdge?>{from: null};
      final queue = Queue<String>()..add(from);
      while (queue.isNotEmpty) {
        final stop = queue.removeFirst();
        if (stop == to) {
          final route = <GraphEdge>[];
          for (var at = to; reached[at] != null; at = reached[at]!.from) {
            route.insert(0, reached[at]!);
          }
          return route;
        }
        for (final edge in _out[stop] ?? const <GraphEdge>[]) {
          if (reached.containsKey(edge.to) || (edge.to != to && accepts != null && !accepts(edge.to))) {
            continue;
          }
          reached[edge.to] = edge;
          queue.add(edge.to);
        }
      }
      return null;
    }

    if (from == to) {
      return null;
    }
    return (through == null ? null : search(through)) ?? search(null);
  }
}

/// The key of a stop in the graph of [branches]: its stop area's id, with its name for a stop area one of them stops at
/// under two names (two quays, as the 277 at "Nanterre - Université RER" then "- Gascogne", or at "Voltaire
/// Lumières" then "Place Voltaire" with "Gabriel Péri" between: two stops, not a loop). A stop area served twice under
/// one name stays one stop: a loop coming back to it.
String Function(StopRef stop) graphKey(List<LineBranch> branches) {
  final split = <String>{};
  for (final branch in branches) {
    final names = <String, String>{};
    for (final stop in branch.stops) {
      if (names.putIfAbsent(stop.id, () => stop.name) != stop.name) {
        split.add(stop.id);
      }
    }
  }
  return (stop) => split.contains(stop.id) ? '${stop.id}\n${stop.name}' : stop.id;
}

/// The stop list of [branches] (one direction, or the branches to one destination) as a [LineGraph]. The branches of
/// the [otherWay] (both ways: the other directions' branches) add, read against their direction, the stops only they
/// serve and the stretches only they run; those sharing no stop with [branches] are left out.
///
/// A stretch skipping stops that another way through them links (a train not stopping everywhere) is not drawn: the
/// way through them is. A stretch coming back to a stop listed before is drawn up the list (a loop), unless the line
/// runs the same stretch down too (a bus going back the way it came, at the end of a loop).
LineGraph lineGraph(List<LineBranch> branches, {List<LineBranch> otherWay = const []}) {
  final ordered = [...branches]..sort((a, b) => b.tripCount.compareTo(a.tripCount));
  final keyOf = graphKey([...branches, ...otherWay]);
  final stops = <String, StopRef>{};
  final weights = <(String, String), int>{};
  final forwardEdges = <(String, String)>{};
  final forwardStops = <String>{};
  final otherWayStops = <String>{};
  final starts = <String>[];
  final termini = <String>{};

  void add(List<StopRef> sequence, int trips, {required bool forward}) {
    for (final stop in sequence) {
      stops.putIfAbsent(keyOf(stop), () => stop);
    }
    for (var i = 0; i + 1 < sequence.length; i++) {
      final edge = (keyOf(sequence[i]), keyOf(sequence[i + 1]));
      if (edge.$1 == edge.$2) {
        continue;
      }
      weights[edge] = (weights[edge] ?? 0) + trips;
      if (forward) {
        forwardEdges.add(edge);
      }
    }
  }

  for (final branch in ordered) {
    final sequence = stopsOnce(branch);
    if (sequence.isEmpty) {
      continue;
    }
    add(sequence, branch.tripCount, forward: true);
    forwardStops.addAll(sequence.map(keyOf));
    starts.add(keyOf(sequence.first));
    termini.addAll({keyOf(sequence.first), keyOf(sequence.last)});
  }
  for (final branch in [...otherWay]..sort((a, b) => b.tripCount.compareTo(a.tripCount))) {
    final sequence = stopsOnce(branch).reversed.toList();
    if (sequence.any((stop) => forwardStops.contains(keyOf(stop)))) {
      add(sequence, branch.tripCount, forward: false);
      otherWayStops.addAll(sequence.map(keyOf));
    }
  }
  if (stops.isEmpty) {
    return LineGraph(rows: const [], edges: const [], stops: const {});
  }

  // The stretches of the listed direction first, then the busiest: the order lanes and stops are given in
  final first = {for (final (index, edge) in weights.keys.indexed) edge: index};
  int byWeight((String, String) a, (String, String) b) {
    final forward = (forwardEdges.contains(a) ? 0 : 1).compareTo(forwardEdges.contains(b) ? 0 : 1);
    if (forward != 0) {
      return forward;
    }
    final weight = weights[b]!.compareTo(weights[a]!);
    return weight != 0 ? weight : first[a]!.compareTo(first[b]!);
  }

  Map<String, List<String>> outOf(Iterable<(String, String)> edges) {
    final out = <String, List<String>>{};
    for (final edge in [...edges]..sort(byWeight)) {
      (out[edge.$1] ??= []).add(edge.$2);
    }
    return out;
  }

  // A stretch skipping stops another way links (a direct train): left out, one after the other (the least run
  // first, the busiest branch's last), so that what one can reach stays reachable. Each direction's only by stops it
  // serves: a stop only one direction serves is another way for the other one, not a stop skipped (the 276's Général
  // Leclerc, served towards Asnières only: the buses towards La Défense run beside it, on a lane of their own).
  final all = outOf(weights.keys);
  final skipped = <(String, String)>{};
  bool reachable(String from, String to, (String, String) without) {
    final forward = forwardEdges.contains(without);
    final seen = {from};
    final queue = Queue<String>()..add(from);
    while (queue.isNotEmpty) {
      final stop = queue.removeFirst();
      for (final next in all[stop] ?? const <String>[]) {
        if ((stop, next) == without ||
            skipped.contains((stop, next)) ||
            (next != to && !(forward ? forwardStops : otherWayStops).contains(next)) ||
            !seen.add(next)) {
          continue;
        }
        if (next == to) {
          return true;
        }
        queue.add(next);
      }
    }
    return false;
  }

  final busiest = stopsOnce(ordered.firstWhere((branch) => branch.stops.isNotEmpty));
  final busiestEdges = {for (var i = 0; i + 1 < busiest.length; i++) (keyOf(busiest[i]), keyOf(busiest[i + 1]))};
  for (final edge in [...weights.keys]
    ..sort((a, b) => busiestEdges.contains(a) != busiestEdges.contains(b) ? (busiestEdges.contains(a) ? 1 : -1) : byWeight(b, a))) {
    if (reachable(edge.$1, edge.$2, edge)) {
      skipped.add(edge);
    }
  }
  final kept = [
    for (final edge in [...weights.keys]..sort(byWeight))
      if (!skipped.contains(edge)) edge,
  ];
  final out = outOf(kept);

  // The stretches coming back up (loops), found from where the busiest branches start
  final back = <(String, String)>{};
  final visited = <String>{};
  final onPath = <String>{};
  void visit(String stop) {
    visited.add(stop);
    onPath.add(stop);
    for (final next in out[stop] ?? const <String>[]) {
      if (onPath.contains(next)) {
        back.add((stop, next));
      } else if (!visited.contains(next)) {
        visit(next);
      }
    }
    onPath.remove(stop);
  }

  for (final stop in [...starts, ...stops.keys]) {
    if (!visited.contains(stop)) {
      visit(stop);
    }
  }
  final keptSet = kept.toSet();
  final down = [
    for (final edge in kept)
      if (!back.contains(edge)) edge,
  ];
  final up = [
    for (final edge in back)
      // The same stretch run down too: nothing more to draw
      if (!keptSet.contains((edge.$2, edge.$1))) edge,
  ];

  // The parts of the line sharing no stop, the busiest branch's first
  final linked = <String, Set<String>>{};
  for (final (from, to) in kept) {
    (linked[from] ??= {}).add(to);
    (linked[to] ??= {}).add(from);
  }
  final partOf = <String, int>{};
  var parts = 0;
  for (final stop in [...starts, ...stops.keys]) {
    if (partOf.containsKey(stop)) {
      continue;
    }
    final queue = Queue<String>()..add(stop);
    partOf[stop] = parts;
    while (queue.isNotEmpty) {
      for (final next in linked[queue.removeFirst()] ?? const <String>{}) {
        if (!partOf.containsKey(next)) {
          partOf[next] = parts;
          queue.add(next);
        }
      }
    }
    parts++;
  }

  // The order of the rows: a stop once every stop before it is listed, each branch listed on to its end before the
  // next one (the last one made ready first)
  final downOut = outOf(down);
  final remaining = <String, int>{for (final stop in stops.keys) stop: 0};
  for (final (_, to) in down) {
    remaining[to] = remaining[to]! + 1;
  }
  final into = <String, List<String>>{};
  for (final (from, to) in down) {
    (into[to] ??= []).add(from);
  }

  // The spine: the busiest branch, run on up (down) while a single stop leads into (out of) its end
  final spine = <String>[];
  for (final stop in busiest.map(keyOf)) {
    if (!spine.contains(stop)) {
      spine.add(stop);
    }
  }
  while ((into[spine.first] ?? const []).length == 1 && !spine.contains(into[spine.first]!.single)) {
    spine.insert(0, into[spine.first]!.single);
  }
  while ((downOut[spine.last] ?? const []).length == 1 && !spine.contains(downOut[spine.last]!.single)) {
    spine.add(downOut[spine.last]!.single);
  }
  final onSpine = {for (final (index, stop) in spine.indexed) stop: index};

  // How many stops can be reached from each one, going down, and the first stop of the spine among them
  final reached = <String, Set<String>>{};
  Set<String> below(String stop) => reached[stop] ??= {
        for (final next in downOut[stop] ?? const <String>[]) ...{next, ...below(next)},
      };
  int? joins(String stop) => [
        for (final other in {stop, ...below(stop)})
          ?onSpine[other],
      ].fold<int?>(null, (first, index) => first == null || index < first ? index : first);
  // The last stop of the spine leading to each one
  final leaves = <String, int>{};
  for (final stop in spine) {
    for (final other in below(stop)) {
      if (!onSpine.containsKey(other)) {
        leaves[other] = math.max(leaves[other] ?? -1, onSpine[stop]!);
      }
    }
  }

  // Where each stop is listed along the spine: its own stops in order; a branch running into it just before the stop
  // it joins at; a branch leaving it for its own terminus just after the stop it leaves at when it is shorter than
  // what is left of the spine, else after the spine's end; the rest after them
  final weightOf = <String, int>{};
  for (final MapEntry(key: (from, to), :value) in weights.entries) {
    weightOf[from] = (weightOf[from] ?? 0) + value;
    weightOf[to] = (weightOf[to] ?? 0) + value;
  }
  double placeAlong(String stop) {
    if (onSpine[stop] case final index?) {
      return index.toDouble();
    }
    if (joins(stop) case final index?) {
      return index - 0.5;
    }
    if (leaves[stop] case final index?) {
      final left = spine.length - index - 1;
      return below(stop).length + 1 < left ? index + 0.5 : spine.length + index.toDouble();
    }
    return 2.0 * spine.length;
  }

  final places = <String, double>{};
  double place(String stop) => places[stop] ??= placeAlong(stop);

  // The order of the rows: a stop once every stop before it is listed, the first by its place, then going on from
  // the stop listed last (a branch listed on to its end), then the busiest
  final order = <String>[];
  final gaps = <String>{};
  final ready = <String>{};
  for (var part = 0; part < parts; part++) {
    ready.addAll([
      for (final stop in stops.keys)
        if (partOf[stop] == part && remaining[stop] == 0) stop,
    ]);
    if (ready.isEmpty) {
      continue;
    }
    var gap = order.isNotEmpty;
    while (ready.isNotEmpty) {
      final last = order.isEmpty ? null : order.last;
      bool goesOn(String stop) => last != null && (downOut[last] ?? const <String>[]).contains(stop);
      final stop = ready.reduce((a, b) {
        final byPlace = place(a).compareTo(place(b));
        if (byPlace != 0) {
          return byPlace < 0 ? a : b;
        }
        if (goesOn(a) != goesOn(b)) {
          return goesOn(a) ? a : b;
        }
        return (weightOf[b] ?? 0) > (weightOf[a] ?? 0) ? b : a;
      });
      ready.remove(stop);
      if (gap) {
        gaps.add(stop);
        gap = false;
      }
      order.add(stop);
      for (final next in downOut[stop] ?? const <String>[]) {
        remaining[next] = remaining[next]! - 1;
        if (remaining[next] == 0) {
          ready.add(next);
        }
      }
    }
  }
  final rowOf = {for (final (index, stop) in order.indexed) stop: index};

  final edges = [
    for (final (from, to) in down)
      if (rowOf[from] != null && rowOf[to] != null)
        GraphEdge(from: from, to: to, top: rowOf[from]!, bottom: rowOf[to]!, weight: weights[(from, to)]!),
    for (final (from, to) in up)
      if (rowOf[from] != null && rowOf[to] != null)
        GraphEdge(from: from, to: to, top: rowOf[to]!, bottom: rowOf[from]!, weight: weights[(from, to)]!, back: true),
  ];

  // The lanes, row after row: a stop on the lane of the stretches reaching it, else the first free one; one stretch
  // leaving it on its lane (the spine going on, else the stretch to the closest row: the branch listed next), the
  // others on the free lanes their bend crosses the fewest lanes to. A stretch crossed by a bend is pushed past it
  // and the lanes laid again, until nothing is crossed (or as little as can be)
  final starting = <int, List<GraphEdge>>{};
  final ending = <int, List<GraphEdge>>{};
  for (final edge in edges) {
    (starting[edge.top] ??= []).add(edge);
    (ending[edge.bottom] ??= []).add(edge);
  }
  bool spineEdge(GraphEdge edge) => onSpine.containsKey(edge.from) && onSpine.containsKey(edge.to);
  int rank(GraphEdge edge) => edge.back ? 2 : spineEdge(edge) ? 0 : 1;
  final minLane = <GraphEdge, int>{};
  ({List<GraphRow> rows, int crossings, Map<GraphEdge, int> crossed}) layLanes() {
    final crossed = <GraphEdge, int>{};
    var crossings = 0;
    final busy = <int, GraphEdge>{};
    final rows = <GraphRow>[];
    for (final (index, stop) in order.indexed) {
      final ends = ending[index] ?? const <GraphEdge>[];
      for (final edge in ends) {
        busy.remove(edge.lane);
      }
      final passing = busy.keys.toSet();
      int between(int a, int b) => passing.where((other) => other > math.min(a, b) && other < math.max(a, b)).length;
      // A bend between the stop's lane and [other]: the stretches passing in between are crossed, pushed past it
      void bend(int lane, int other) {
        for (final crossedLane in passing.where((it) => it > math.min(lane, other) && it < math.max(lane, other))) {
          crossings++;
          final edge = busy[crossedLane]!;
          crossed[edge] = math.max(crossed[edge] ?? 0, math.max(lane, other) + 1);
        }
      }

      int fewestCrossings(Iterable<int> candidates, int from) => candidates.reduce((a, b) {
            final byCrossings = between(from, a).compareTo(between(from, b));
            if (byCrossings != 0) {
              return byCrossings < 0 ? a : b;
            }
            final byDistance = (a - from).abs().compareTo((b - from).abs());
            return byDistance < 0 || (byDistance == 0 && a < b) ? a : b;
          });
      var free = 0;
      while (passing.contains(free)) {
        free++;
      }
      // The spine back on the left once it is free there
      final lane = onSpine.containsKey(stop) && !passing.contains(0)
          ? 0
          : ends.isEmpty
              ? free
              : ends.map((edge) => edge.lane).reduce((a, b) {
                  int crossingsInto(int lane) => ends.fold(0, (count, edge) => count + between(edge.lane, lane));
                  final byCrossings = crossingsInto(a).compareTo(crossingsInto(b));
                  return byCrossings < 0 || (byCrossings == 0 && a < b) ? a : b;
                });
      for (final edge in ends) {
        bend(lane, edge.lane);
      }
      final leaving = [...?starting[index]]
        ..sort((a, b) => rank(a) != rank(b) ? rank(a) - rank(b) : a.bottom != b.bottom ? a.bottom - b.bottom : b.weight - a.weight);
      final taken = {...passing};
      for (final edge in leaving) {
        final atLeast = minLane[edge] ?? 0;
        if (!taken.contains(lane) && lane >= atLeast) {
          edge.lane = lane;
        } else {
          final highest = taken.fold(math.max(lane, atLeast), math.max) + 1;
          edge.lane = fewestCrossings([
            for (var candidate = atLeast; candidate <= highest; candidate++)
              if (!taken.contains(candidate)) candidate,
          ], lane);
          bend(lane, edge.lane);
        }
        taken.add(edge.lane);
        busy[edge.lane] = edge;
      }
      rows.add(GraphRow(
        key: stop,
        stop: stops[stop]!,
        lane: lane,
        passing: passing,
        fromTop: {for (final edge in ends) edge.lane},
        toBottom: {for (final edge in leaving) edge.lane},
        terminus: termini.contains(stop),
        otherWayOnly: !forwardStops.contains(stop),
        gapBefore: gaps.contains(stop),
      ));
    }
    return (rows: rows, crossings: crossings, crossed: crossed);
  }

  var best = layLanes();
  var bestLanes = {for (final edge in edges) edge: edge.lane};
  var crossed = best.crossed;
  for (var attempt = 0; attempt < 12 && crossed.isNotEmpty; attempt++) {
    var pushed = false;
    for (final MapEntry(key: edge, value: past) in crossed.entries) {
      if (!spineEdge(edge) && (minLane[edge] ?? 0) < past) {
        minLane[edge] = past;
        pushed = true;
      }
    }
    if (!pushed) {
      break;
    }
    final next = layLanes();
    crossed = next.crossed;
    if (next.crossings < best.crossings) {
      best = next;
      bestLanes = {for (final edge in edges) edge: edge.lane};
    }
  }
  // Lanes no stretch ended up on taken out
  final used = {for (final edge in edges) bestLanes[edge]!, for (final row in best.rows) row.lane}.toList()..sort();
  final dense = {for (final (index, lane) in used.indexed) lane: index};
  for (final edge in edges) {
    edge.lane = dense[bestLanes[edge]]!;
  }
  final rows = [
    for (final row in best.rows)
      GraphRow(
        key: row.key,
        stop: row.stop,
        lane: dense[row.lane]!,
        passing: {for (final lane in row.passing) dense[lane]!},
        fromTop: {for (final lane in row.fromTop) dense[lane]!},
        toBottom: {for (final lane in row.toBottom) dense[lane]!},
        terminus: row.terminus,
        otherWayOnly: row.otherWayOnly,
        gapBefore: row.gapBefore,
      ),
  ];
  return LineGraph(rows: rows, edges: edges, stops: stops);
}

/// Where a vehicle is in the stop list: standing at the stop of [row], or running on [edge], [share] of the way from
/// its top row to its bottom one; [reverse] when it runs up the list (the other direction, a loop coming back);
/// [direct] when it runs past listed stops without stopping (a train not stopping everywhere)
typedef GraphPlacement = ({
  int? row,
  GraphEdge? edge,
  double share,
  bool reverse,
  bool direct,
  Vehicle vehicle,
});

/// The vehicles in [graph]: standing at a stop on its row, else on the stretch between the stop it left and the one it
/// goes to. Vehicles coming from or going to a stop not listed are left out.
///
/// A vehicle running past listed stops it doesn't serve (a direct train) is placed among them where it is on its own
/// path ([pathOf], the map's place): after the last one it has passed, by distance; without its path, as far through
/// them as it is through its ride in time. Its way through them is the one its path runs by.
///
/// [runsUp] tells which way a vehicle standing at a stop goes when neither the stop it left nor its next calls do
/// (its direction against the one listed); down the list without it.
List<GraphPlacement> graphVehicles(
  LineGraph graph,
  List<({Vehicle vehicle, double progress})> vehicles, {
  BranchPath? Function(Vehicle vehicle)? pathOf,
  bool Function(Vehicle vehicle)? runsUp,
}) {
  final placed = <GraphPlacement>[];
  for (final (:vehicle, :progress) in vehicles) {
    final to = graph.rowOfStop(vehicle.toStopId);
    if (to == null) {
      continue;
    }
    final fromId = vehicle.fromStopId;
    final from = fromId == null ? null : graph.rowOfStop(fromId);
    if (isAtStop(vehicle, progress) || fromId == vehicle.toStopId) {
      placed.add((
        row: to,
        edge: null,
        share: 0,
        reverse: _runsUp(graph, vehicle, from, to) ?? runsUp?.call(vehicle) ?? false,
        direct: false,
        vehicle: vehicle,
      ));
      continue;
    }
    if (fromId == null || from == null) {
      continue;
    }
    final path = pathOf?.call(vehicle);
    bool near(String stop) => path?.alongStop(graph.stops[stop]!) != null;
    final through = path == null ? null : near;
    // Run the way the stretches go, else against it (the other direction); between the rows of its stop areas closest
    // to each other on the way (a stop area listed twice: two of its quays)
    List<GraphEdge>? shortest(Iterable<(String, String)> pairs) => pairs
        .map((pair) => graph.route(pair.$1, pair.$2, through: through))
        .nonNulls
        .fold<List<GraphEdge>?>(null, (best, route) => best == null || route.length < best.length ? route : best);
    final fromKeys = graph.keysOf[fromId]!;
    final toKeys = graph.keysOf[vehicle.toStopId]!;
    final forward = shortest([
      for (final a in fromKeys)
        for (final b in toKeys) (a, b),
    ]);
    final backward = forward == null
        ? shortest([
            for (final a in fromKeys)
              for (final b in toKeys) (b, a),
          ])
        : null;
    final route = forward ?? backward?.reversed.toList();
    if (route == null) {
      continue;
    }
    // The stops on its way, in the order it runs them
    final ids = [
      forward != null ? route.first.from : route.first.to,
      for (final edge in route) forward != null ? edge.to : edge.from,
    ];
    var position = progress * route.length;
    if (route.length > 1 && path != null) {
      final along = path.alongOf(vehicle, progress);
      if (along != null) {
        position = _alongPosition([for (final id in ids) graph.stops[id]!], path, along) ?? position;
      }
    }
    final k = position.floor().clamp(0, route.length - 1).toInt();
    final edge = route[k];
    final share = (position - k).clamp(0.0, 1.0);
    final runningDown = graph.rowOf[ids[k + 1]]! > graph.rowOf[ids[k]]!;
    placed.add((
      row: null,
      edge: edge,
      share: runningDown ? share : 1 - share,
      reverse: !runningDown,
      direct: route.length > 1,
      vehicle: vehicle,
    ));
  }
  return placed;
}

/// Whether [vehicle], standing at row [to], runs up the list: it came from a lower row, else its next stop listed is
/// on a higher one; null without either
bool? _runsUp(LineGraph graph, Vehicle vehicle, int? from, int to) {
  if (from != null && from != to) {
    return from > to;
  }
  for (final call in vehicle.calls) {
    final next = graph.rowOfStop(call.stopId);
    if (next != null && next != to) {
      return next < to;
    }
  }
  return null;
}

/// Where a vehicle running from `stops.first` to `stops.last` is among the stops between, as a fractional index: the
/// stops between projected on its own [path], it is after the last one it has passed, as far to the next one as it is
/// in meters ([at]: where it is, and where the stops it left and goes to are, along its path); null when a stop between
/// is off its path
double? _alongPosition(List<StopRef> stops, BranchPath path, ({double along, double from, double to}) at) {
  var previous = at.from;
  for (var k = 0; k + 1 < stops.length; k++) {
    final last = k + 2 == stops.length;
    final next = last ? at.to : path.alongStop(stops[k + 1], minAlong: previous);
    if (next == null) {
      return null;
    }
    if (at.along < next || last) {
      final share = next <= previous ? 0.0 : ((at.along - previous) / (next - previous)).clamp(0.0, 1.0);
      return k + share;
    }
    previous = next;
  }
  return (stops.length - 1).toDouble();
}
