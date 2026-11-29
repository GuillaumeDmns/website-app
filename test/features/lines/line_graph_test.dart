import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:website_app/core/api/models.dart';
import 'package:website_app/features/lines/line_graph.dart';
import 'package:website_app/features/lines/line_screen.dart';
import 'package:website_app/features/lines/line_vehicles.dart';
import 'package:website_app/l10n/l10n.dart';
import 'package:material_ui/material_ui.dart';

StopRef stop(String id) => StopRef(id: id, name: id, lat: 48.8, lon: 2.3);

LineBranch branch(String headsign, int trips, List<String> stops) =>
    LineBranch(headsign: headsign, tripCount: trips, stops: [for (final id in stops) stop(id)]);

Vehicle vehicle(String id, {String? from, required String to, int direction = 0, int branch = 0}) => Vehicle(
      id: id,
      direction: direction,
      branch: branch,
      fromStopId: from,
      toStopId: to,
      progress: 0.5,
      expectedAt: DateTime.utc(2026, 11, 21, 12),
    );

/// Each row as `stop@lane`
List<String> layout(LineGraph graph) => [for (final row in graph.rows) '${row.stop.id}@${row.lane}'];

GraphRow row(LineGraph graph, String id) => graph.rows[graph.rowOf[id]!];

/// How many lanes a bend into or out of a stop crosses
int crossings(LineGraph graph) => graph.rows.fold(0, (count, row) => count + [
      for (final lane in {...row.fromTop, ...row.toBottom})
        for (final other in row.passing)
          if (other > math.min(lane, row.lane) && other < math.max(lane, row.lane)) other,
    ].length);

GraphEdge edge(LineGraph graph, String from, String to) =>
    graph.edges.singleWhere((edge) => edge.from == from && edge.to == to);

void main() {
  setUp(() => useLocale(const Locale('fr')));

  // Like the RER B going north: branches at both ends (Saint-Rémy or Robinson, CDG or Mitry)
  final north = [
    branch('CDG', 1000, ['StRemy', 'Massy', 'BourgLaReine', 'Chatelet', 'Aulnay', 'Sevran', 'CDG']),
    branch('Mitry', 350, ['Robinson', 'Sceaux', 'BourgLaReine', 'Chatelet', 'Aulnay', 'Vert', 'Mitry']),
    branch('CDG', 300, ['Robinson', 'Sceaux', 'BourgLaReine', 'Chatelet', 'Aulnay', 'Sevran', 'CDG']),
    branch('Mitry', 290, ['StRemy', 'Massy', 'BourgLaReine', 'Chatelet', 'Aulnay', 'Vert', 'Mitry']),
  ];

  group('lineGraph', () {
    test('lists each branch to its end on its own lane, the busiest on the left, joining and parting where they do', () {
      final graph = lineGraph(north);

      expect(layout(graph), [
        'StRemy@0', 'Massy@0', 'Robinson@1', 'Sceaux@1', 'BourgLaReine@0', 'Chatelet@0', 'Aulnay@0', //
        'Sevran@0', 'CDG@0', 'Vert@1', 'Mitry@1',
      ]);
      expect(graph.laneCount, 2);
      // Robinson's lane goes by Massy, then bends into Bourg-la-Reine
      expect(row(graph, 'Massy').passing, isEmpty);
      expect(row(graph, 'Robinson').passing, {0});
      expect(row(graph, 'BourgLaReine').fromTop, {0, 1});
      // Mitry's lane leaves Aulnay and goes by Sevran and CDG
      expect(row(graph, 'Aulnay').toBottom, {0, 1});
      expect(row(graph, 'CDG').passing, {1});
      expect(row(graph, 'Vert').fromTop, {1});
      expect([for (final row in graph.rows) if (row.terminus) row.stop.id], ['StRemy', 'Robinson', 'CDG', 'Mitry']);
    });

    test('runs a branch joining the busiest one at its first stop straight into it (the RER D from Malesherbes)', () {
      final graph = lineGraph([
        branch('Creil', 500, ['Corbeil', 'Evry', 'Juvisy', 'VSG', 'GareDeLyon', 'Orry', 'Creil']),
        branch('Creil', 300, ['Melun', 'Combs', 'VSG', 'GareDeLyon', 'Orry', 'Creil']),
        branch('Corbeil', 200, ['Malesherbes', 'Mennecy', 'Corbeil']),
        branch('Orry', 100, ['Corbeil', 'Evry', 'Juvisy', 'VSG', 'GareDeLyon', 'Orry']),
      ]);

      expect(layout(graph), [
        'Malesherbes@0', 'Mennecy@0', 'Corbeil@0', 'Evry@0', 'Juvisy@0', //
        'Melun@1', 'Combs@1', 'VSG@0', 'GareDeLyon@0', 'Orry@0', 'Creil@0',
      ]);
      // The rail reaches Corbeil's dot from above, and Corbeil, where trains start, is a terminus
      expect(row(graph, 'Corbeil').fromTop, {0});
      expect(row(graph, 'Corbeil').toBottom, {0});
      expect(row(graph, 'Corbeil').terminus, isTrue);
      expect(row(graph, 'Orry').terminus, isTrue);
      // Melun's lane bends into Villeneuve-Saint-Georges
      expect(row(graph, 'VSG').fromTop, {0, 1});
      expect(row(graph, 'Melun').passing, {0});
    });

    test('draws the two ways to the same terminus side by side, and the branches off them (the line J to Mantes)', () {
      final graph = lineGraph([
        branch('Mantes', 400, ['StLazare', 'Houilles', 'Poissy', 'Villennes', 'Aubergenville', 'Mantes', 'Vernon']),
        branch('Mantes', 300, ['StLazare', 'Houilles', 'Conflans', 'Triel', 'Meulan', 'Mantes']),
        branch('Gisors', 90, ['StLazare', 'Houilles', 'Conflans', 'Triel', 'Chars', 'Gisors']),
        // A train not stopping everywhere: no stretch of its own
        branch('Mantes', 80, ['StLazare', 'Poissy', 'Mantes']),
      ]);

      expect(layout(graph), [
        'StLazare@0', 'Houilles@0', 'Poissy@0', 'Villennes@0', 'Aubergenville@0', //
        'Conflans@1', 'Triel@1', 'Chars@1', 'Gisors@1', 'Meulan@2', 'Mantes@0', 'Vernon@0',
      ]);
      expect(graph.laneCount, 3);
      expect(row(graph, 'Houilles').toBottom, {0, 1});
      expect(row(graph, 'Triel').toBottom, {1, 2});
      expect(row(graph, 'Mantes').fromTop, {0, 2});
      // Gisors, ending soon, listed before the way on to Mantes, on the lane it was on
      expect(row(graph, 'Chars').passing, {0, 2});
      expect(row(graph, 'Mantes').passing, isEmpty);
      expect(graph.edges.where((edge) => edge.from == 'StLazare' && edge.to == 'Poissy'), isEmpty);
      expect(graph.edges.where((edge) => edge.from == 'Poissy' && edge.to == 'Mantes'), isEmpty);
    });

    test('lays the lanes so that no bend crosses another lane (the line J from Paris)', () {
      final graph = lineGraph([
        branch('Ermont', 500, ['StLazare', 'Asnieres', 'Argenteuil', 'Sannois', 'Ermont']),
        branch('Mantes', 380, ['StLazare', 'Asnieres', 'Argenteuil', 'ValArgenteuil', 'Conflans', 'FinOise', 'Limay', 'MantesStation', 'Mantes']),
        branch('Gisors', 340, ['StLazare', 'Asnieres', 'Argenteuil', 'ValArgenteuil', 'Conflans', 'Eragny', 'Gisors']),
        branch('Vernon', 280, ['StLazare', 'Houilles', 'Poissy', 'Epone', 'MantesStation', 'Mantes', 'Vernon']),
      ]);

      expect(crossings(graph), 0);
      expect(graph.laneCount, 3);
      // Poissy's lane on the outside, Conflans' between it and the line to Ermont
      expect(edge(graph, 'StLazare', 'Houilles').lane, 2);
      expect(edge(graph, 'Argenteuil', 'ValArgenteuil').lane, 1);
    });

    test('draws a loop at the end of the line coming back up, the way back by the same stops once', () {
      final graph = lineGraph([
        branch('Gare', 100, ['Gare', 'Centre', 'Place', 'Parc', 'Hopital', 'College', 'Place', 'Centre', 'Gare']),
      ]);

      expect(layout(graph), ['Gare@0', 'Centre@0', 'Place@0', 'Parc@0', 'Hopital@0', 'College@0']);
      final loop = edge(graph, 'College', 'Place');
      expect((loop.back, loop.top, loop.bottom, loop.lane), (true, 2, 5, 1));
      expect(graph.edges.where((edge) => edge.back), [loop]);
      expect(row(graph, 'Place').toBottom, {0, 1});
      expect(row(graph, 'Hopital').passing, {1});
      expect(row(graph, 'College').fromTop, {0, 1});
      expect(row(graph, 'College').toBottom, isEmpty);
    });

    test('draws a circular line coming back to its first stop', () {
      final graph = lineGraph([branch('A', 100, ['A', 'B', 'C', 'D', 'A'])]);

      expect(layout(graph), ['A@0', 'B@0', 'C@0', 'D@0']);
      final back = edge(graph, 'D', 'A');
      expect((back.back, back.top, back.bottom, back.lane), (true, 0, 3, 1));
    });

    test('lists a part of the line sharing no stop with the others after a gap', () {
      final graph = lineGraph([branch('C', 100, ['A', 'B', 'C']), branch('Z', 50, ['X', 'Z'])]);

      expect(layout(graph), ['A@0', 'B@0', 'C@0', 'X@0', 'Z@0']);
      expect([for (final row in graph.rows) row.gapBefore], [false, false, false, true, false]);
    });

    test('keeps a line without branches on one lane', () {
      final graph = lineGraph([branch('Nation', 100, ['A', 'B', 'C'])]);

      expect(layout(graph), ['A@0', 'B@0', 'C@0']);
      expect(graph.laneCount, 1);
      expect(row(graph, 'A').fromTop, isEmpty);
      expect(row(graph, 'C').toBottom, isEmpty);
    });
  });

  group('both ways', () {
    // A bus going A → E by B and C, coming back E → A by Y and X instead
    final going = branch('E', 100, ['A', 'B', 'C', 'D', 'E']);
    final back = branch('A', 100, ['E', 'D', 'Y', 'X', 'A']);
    final graph = lineGraph([going], otherWay: [back]);

    test('lists the stops only the other direction serves on a lane of their own, read against their direction', () {
      expect(layout(graph), ['A@0', 'B@0', 'C@0', 'X@1', 'Y@1', 'D@0', 'E@0']);
      expect([for (final row in graph.rows) if (row.otherWayOnly) row.stop.id], ['X', 'Y']);
      expect(row(graph, 'D').fromTop, {0, 1});
    });

    test('places the other direction\'s vehicles on its own stops, running up the list', () {
      final placed = graphVehicles(graph, [
        (vehicle: vehicle('up', from: 'D', to: 'Y', direction: 1), progress: 0.25),
      ]).single;

      expect((placed.edge, placed.reverse), (edge(graph, 'Y', 'D'), true));
      // A quarter of the way from D, which is the stretch's bottom
      expect(placed.share, closeTo(0.75, 1e-9));
    });

    test('keeps the listed direction\'s stretch beside a stop only the other one serves, even run more (the 163)', () {
      final extra = lineGraph(
        [branch('D', 100, ['A', 'B', 'C', 'D'])],
        otherWay: [branch('A', 200, ['D', 'C', 'X', 'B', 'A'])],
      );

      expect(layout(extra), ['A@0', 'B@0', 'X@1', 'C@0', 'D@0']);
      expect(edge(extra, 'B', 'C').lane, 0);
      expect(row(extra, 'X').otherWayOnly, isTrue);
    });

    test('runs the other direction beside a stop only the listed one serves (the 276 at Général Leclerc)', () {
      final leclerc = lineGraph(
        [branch('E', 100, ['A', 'B', 'L', 'C', 'E'])],
        otherWay: [branch('A', 100, ['E', 'C', 'B', 'A'])],
      );

      expect(layout(leclerc), ['A@0', 'B@0', 'L@0', 'C@0', 'E@0']);
      // B → C, run towards A only, on a lane of its own by L
      expect(edge(leclerc, 'B', 'C').lane, 1);
      expect(row(leclerc, 'L').passing, {1});
      expect(row(leclerc, 'L').otherWayOnly, isFalse);
    });

    test('leaves out a stretch of the other direction skipping a stop it serves too (a direct bus back)', () {
      final direct = lineGraph(
        [branch('E', 100, ['A', 'B', 'L', 'C', 'E'])],
        otherWay: [branch('A', 100, ['E', 'C', 'L', 'B', 'A']), branch('A', 20, ['E', 'C', 'B', 'A'])],
      );

      expect(layout(direct), ['A@0', 'B@0', 'L@0', 'C@0', 'E@0']);
      expect(direct.edges.where((edge) => edge.from == 'B' && edge.to == 'C'), isEmpty);
    });

    test('adds nothing for a direction serving the same stops back', () {
      final same = lineGraph([going], otherWay: [branch('A', 100, ['E', 'D', 'C', 'B', 'A'])]);
      expect(layout(same), ['A@0', 'B@0', 'C@0', 'D@0', 'E@0']);
    });

    test('leaves out the other direction\'s branches sharing no stop', () {
      expect(lineGraph([going], otherWay: [branch('Q', 10, ['P', 'Q'])]).rows, hasLength(5));
    });
  });

  group('two quays of a stop area', () {
    // Like the 277: two quays of Nanterre Université in a row, Voltaire Lumières and Place Voltaire (one stop area)
    // with Gabriel Péri between them
    StopRef quay(String id, String name) => StopRef(id: id, name: name, lat: 48.8, lon: 2.3);
    final forth = LineBranch(headsign: 'Bords de Seine', tripCount: 360, stops: [
      quay('Anatole', 'Anatole France'), quay('U', 'Université RER'), quay('U', 'Université RER - Gascogne'),
      quay('Hanriot', 'François Hanriot'), quay('V', 'Voltaire Lumières'), quay('Peri', 'Gabriel Péri'),
      quay('V', 'Place Voltaire'), quay('Seine', 'Bords de Seine'),
    ]);
    final back = LineBranch(headsign: 'Anatole France', tripCount: 363, stops: forth.stops.reversed.toList());

    test('lists each quay as a stop of its own, without a loop, both ways too', () {
      for (final graph in [lineGraph([forth]), lineGraph([forth], otherWay: [back])]) {
        expect([for (final row in graph.rows) row.stop.name], [
          'Anatole France', 'Université RER', 'Université RER - Gascogne', 'François Hanriot', 'Voltaire Lumières', //
          'Gabriel Péri', 'Place Voltaire', 'Bords de Seine',
        ]);
        expect(graph.laneCount, 1);
        expect(graph.edges.where((edge) => edge.back), isEmpty);
        expect(graph.rows.where((row) => row.otherWayOnly), isEmpty);
      }
    });

    test('places a vehicle at the quay of its stop area on its way', () {
      final graph = lineGraph([forth]);
      final placed = graphVehicles(graph, [
        (vehicle: vehicle('coming', from: 'Hanriot', to: 'V'), progress: 0.5),
        (vehicle: vehicle('leaving', from: 'Peri', to: 'V'), progress: 0.5),
        (vehicle: vehicle('going', from: 'V', to: 'Seine'), progress: 0.5),
      ]);

      final byId = {for (final placement in placed) placement.vehicle.id: placement};
      expect((byId['coming']!.edge!.top, byId['coming']!.edge!.bottom, byId['coming']!.reverse), (3, 4, false));
      expect((byId['leaving']!.edge!.top, byId['leaving']!.edge!.bottom, byId['leaving']!.reverse), (5, 6, false));
      expect((byId['going']!.edge!.top, byId['going']!.edge!.bottom, byId['going']!.reverse), (6, 7, false));
    });

    test('keeps a stop area served twice under one name one stop: a loop', () {
      final loop = lineGraph([branch('E', 10, ['A', 'M', 'B', 'M', 'E'])]);

      expect([for (final row in loop.rows) row.stop.id], ['A', 'M', 'B', 'E']);
    });
  });

  group('graphVehicles', () {
    final graph = lineGraph(north);

    test('places a vehicle between two stops, on a branch too, leaving a fork or joining', () {
      final placed = graphVehicles(graph, [
        (vehicle: vehicle('trunk', from: 'Massy', to: 'BourgLaReine'), progress: 0.5),
        (vehicle: vehicle('mitry', from: 'Vert', to: 'Mitry'), progress: 0.5),
        (vehicle: vehicle('leaving', from: 'Aulnay', to: 'Vert'), progress: 0.2),
      ]);

      final byId = {for (final placement in placed) placement.vehicle.id: placement};
      expect((byId['trunk']!.edge, byId['trunk']!.share, byId['trunk']!.reverse), (edge(graph, 'Massy', 'BourgLaReine'), 0.5, false));
      expect(byId['mitry']!.edge, edge(graph, 'Vert', 'Mitry'));
      expect((byId['leaving']!.edge!.lane, byId['leaving']!.share), (1, 0.2));
    });

    test('places a vehicle standing at a stop where branches join on its row', () {
      final placed = graphVehicles(graph, [(vehicle: vehicle('standing', from: 'Sceaux', to: 'BourgLaReine'), progress: 1)]);

      expect((placed.single.row, placed.single.edge), (graph.rowOf['BourgLaReine'], null));
    });

    test('turns a vehicle standing at a stop the way it goes', () {
      final placed = graphVehicles(graph, [
        (vehicle: vehicle('down', from: 'Massy', to: 'BourgLaReine'), progress: 1),
        (vehicle: vehicle('up', from: 'Chatelet', to: 'BourgLaReine', direction: 1), progress: 1),
      ]);

      expect({for (final placement in placed) placement.vehicle.id: placement.reverse}, {'down': false, 'up': true});
    });

    test('turns a vehicle standing at its first stop by its next one, else by its direction', () {
      final next = [VehicleCall(stopId: 'Massy', expectedAt: DateTime.utc(2026, 11, 21, 12, 5))];
      final placed = graphVehicles(
        graph,
        [
          (vehicle: vehicle('first', to: 'BourgLaReine', direction: 1).copyWith(calls: next), progress: 1),
          (vehicle: vehicle('unknown', to: 'Chatelet', direction: 1), progress: 1),
        ],
        runsUp: (vehicle) => vehicle.direction == 1,
      );

      expect([for (final placement in placed) (placement.row, placement.reverse)], [(4, true), (5, true)]);
    });

    test('runs the other direction up the list', () {
      final placed = graphVehicles(graph, [
        (vehicle: vehicle('south', from: 'Chatelet', to: 'BourgLaReine', direction: 1), progress: 0.25),
      ]);

      expect((placed.single.edge, placed.single.reverse, placed.single.share), (edge(graph, 'BourgLaReine', 'Chatelet'), true, 0.75));
    });

    test('runs a loop coming back up the list, and the way back by the same stops up it too', () {
      final loop = lineGraph([
        branch('Gare', 100, ['Gare', 'Centre', 'Place', 'Parc', 'Hopital', 'College', 'Place', 'Centre', 'Gare']),
      ]);
      final placed = graphVehicles(loop, [
        (vehicle: vehicle('loop', from: 'College', to: 'Place'), progress: 0.5),
        (vehicle: vehicle('back', from: 'Place', to: 'Centre'), progress: 0.5),
      ]);

      expect([for (final placement in placed) (placement.edge, placement.reverse)], [
        (edge(loop, 'College', 'Place'), true),
        (edge(loop, 'Centre', 'Place'), true),
      ]);
    });

    test('leaves out a vehicle coming from a stop not listed', () {
      expect(graphVehicles(graph, [(vehicle: vehicle('lost', from: 'Elsewhere', to: 'Massy'), progress: 0.5)]), isEmpty);
    });
  });

  group('a train not stopping everywhere', () {
    // A, B, C close together, then D 8 km further: uneven, like a suburb's stations then the run into Paris
    StopRef at(String id, double km) => StopRef(id: id, name: id, lat: 48.8, lon: 2.0 + km * 0.013662);
    final stopping = LineBranch(headsign: 'D', tripCount: 100, stops: [at('A', 0), at('B', 1), at('C', 2), at('D', 10)]);
    final direct = LineBranch(headsign: 'D', tripCount: 50, stops: [at('A', 0), at('D', 10)]);
    final graph = lineGraph([stopping, direct]);
    final train = vehicle('direct', from: 'A', to: 'D', branch: 1);

    test('is listed among the stops it runs past where it is on its path, as on the map', () {
      // Halfway in time through A → D is 5 km on: past C already (by stop count it would be between B and C)
      final placed = graphVehicles(graph, [(vehicle: train, progress: 0.5)], pathOf: (_) => BranchPath(direct)).single;

      expect(placed.direct, isTrue);
      expect(placed.edge, edge(graph, 'C', 'D'));
      expect(placed.share, closeTo(0.375, 0.05));
    });

    test('goes by its time through them without its path', () {
      final placed = graphVehicles(graph, [(vehicle: train, progress: 0.5)]).single;

      expect((placed.direct, placed.edge, placed.share), (true, edge(graph, 'B', 'C'), 0.5));
    });

    test('is not direct between two stops next to each other', () {
      final placed = graphVehicles(graph, [(vehicle: train.copyWith(fromStopId: 'C', branch: 0), progress: 0.5)]).single;

      expect(placed.direct, isFalse);
    });

    test('takes the way its own path runs by when two ways lead to its next stop', () {
      // From H, by P (north) or by C (south) to M, 20 km west
      StopRef point(String id, double north, double km) =>
          StopRef(id: id, name: id, lat: 48.8 + north * 0.009, lon: 2.0 + km * 0.013662);
      final byPoissy = LineBranch(headsign: 'M', tripCount: 100, stops: [point('H', 0, 0), point('P', 5, 10), point('M', 0, 20)]);
      final byConflans = LineBranch(headsign: 'M', tripCount: 60, stops: [point('H', 0, 0), point('C', -5, 10), point('M', 0, 20)]);
      final directByConflans = LineBranch(headsign: 'M', tripCount: 20, stops: [point('H', 0, 0), point('M', 0, 20)]);
      final both = lineGraph([byPoissy, byConflans, directByConflans]);
      final placed = graphVehicles(
        both,
        [(vehicle: vehicle('direct', from: 'H', to: 'M', branch: 2), progress: 0.25)],
        pathOf: (_) => BranchPath(byConflans),
      ).single;

      expect(placed.edge, edge(both, 'H', 'C'));
    });
  });

  test('names a direction after its termini', () {
    expect(directionLabel(LineDirection(directionId: 0, branches: north)), 'Vers CDG / Mitry');
    expect(
      directionLabel(LineDirection(directionId: 1, branches: [
        branch('Mantes', 300, ['P', 'M']),
        branch('Rambouillet', 290, ['P', 'R']),
        branch('Dreux', 160, ['P', 'D']),
      ])),
      'Vers Mantes +2',
    );
    expect(destinationsOf(LineDirection(directionId: 0, branches: north)), ['CDG', 'Mitry']);
  });
}
