import 'package:flutter_test/flutter_test.dart';
import 'package:website_app/core/api/models.dart';
import 'package:website_app/core/utils/disruption_title.dart';

import '../../support/samples.dart';

void main() {
  const l = LineSummary(id: 'C01740', name: 'L', mode: TransportMode.transilien);
  const t2 = LineSummary(id: 'C01390', name: 'T2', mode: TransportMode.tram);

  test("beside a line's badge, IDFM's title goes without the line's name", () {
    expect(titleBeside(l, 'Ligne L : travaux entre Paris Saint-Lazare et Saint-Cloud'), 'Travaux entre Paris Saint-Lazare et Saint-Cloud');
    expect(titleBeside(rerA, 'RER A : trafic interrompu'), 'Trafic interrompu');
    expect(titleBeside(metro1, 'Métro 1 : Travaux - Station(s) non desservie(s)'), 'Travaux - Station(s) non desservie(s)');
    expect(titleBeside(bus38, 'Bus 38\u00a0: arrêt Châtelet non desservi'), 'Arrêt Châtelet non desservi');
    expect(titleBeside(t2, 'Tram T2 : arrêt non desservi'), 'Arrêt non desservi');
  });

  test('a title naming another line, several, or none is kept as it is', () {
    for (final title in [
      'Bus 340 : travaux',
      'RER A, B : trafic perturbé',
      'Bus : nouveaux horaires',
      'RER A : ',
      'Trafic interrompu sur la ligne',
      'Travaux du RER A : fermeture',
      '',
    ]) {
      expect(titleBeside(rerA, title), title);
    }
  });

  test('under the state of the line, a title saying nothing more is left out', () {
    expect(titleUnder(rerA, 'RER A : travaux', 'Travaux'), isNull);
    expect(titleUnder(rerA, 'RER A : travaux à Boissy', 'Travaux'), 'Travaux à Boissy');
    expect(titleUnder(rerA, 'Bus 340 : travaux', 'Travaux'), 'Bus 340 : travaux');
  });
}
