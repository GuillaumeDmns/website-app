import 'package:flutter_test/flutter_test.dart';
import 'package:website_app/core/api/models.dart';
import 'package:website_app/features/lines/line_screen.dart';

import '../../support/samples.dart';

/// A run ending short of its terminus (L2): the bus 140 "Vers Petit Gennevilliers" among those towards Argenteuil
void main() {
  StopRef stop(String name) => StopRef(id: 'IDFM:$name', name: name, lat: 48.9, lon: 2.3);
  final detail = LineDetail(line: bus38, directions: [
    LineDirection(directionId: 0, branches: [
      LineBranch(headsign: 'Argenteuil', tripCount: 100, stops: [stop('Gramme'), stop('Petit Gennevilliers'), stop('Argenteuil')]),
    ]),
  ]);
  Vehicle towards(String? destination) => Vehicle(
        id: 'v',
        destination: destination,
        direction: 0,
        branch: 0,
        toStopId: 'IDFM:Petit Gennevilliers',
        progress: 0.5,
        expectedAt: DateTime.utc(2026, 12, 7, 20),
      );

  test('a destination named after a stop of its branch before the terminus is a short run', () {
    expect(partialTerminus(detail, towards('PETIT-GENNEVILLIERS')), 'Petit Gennevilliers');
    // Its terminus, nothing said
    expect(partialTerminus(detail, towards('Argenteuil')), isNull);
    // No stop of its branch, or nothing known: nothing said
    expect(partialTerminus(detail, towards('Dépôt')), isNull);
    expect(partialTerminus(detail, towards(null)), isNull);
    expect(plainName("Saint-Ouen l'Aumône  "), 'saint ouen l aumone');
  });

  test('why: the line\'s active disruption naming the stop', () {
    const works = Disruption(
      id: 'w',
      severity: DisruptionSeverity.disrupted,
      category: DisruptionCategory.works,
      title: 'Bus 140 : travaux',
      message: 'Terminus provisoire à Petit-Gennevilliers.',
      active: true,
    );
    expect(partialTerminusCause([works], 'Petit Gennevilliers'), DisruptionCategory.works);
    expect(partialTerminusCause([works.copyWith(active: false)], 'Petit Gennevilliers'), isNull);
    expect(partialTerminusCause([works], 'Gramme'), isNull);
  });
}
