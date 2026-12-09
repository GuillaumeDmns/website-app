import 'package:flutter_test/flutter_test.dart';
import 'package:website_app/core/api/models.dart';
import 'package:website_app/features/stops/widgets/stop_line_chips.dart';

import '../../support/samples.dart';

void main() {
  LineSummary bus(String name) => LineSummary(id: 'B$name', name: name, mode: TransportMode.bus);
  const tram = LineSummary(id: 'T2', name: 'T2', mode: TransportMode.tram);
  const replacement = LineSummary(id: 'RA', name: 'A', mode: TransportMode.bus, replacement: true);

  test("a stop's lines by kind as on the map, its many buses together, the replacement buses apart and last", () {
    final buses = [for (final name in ['73', '144', '158', '159', '160']) bus(name)];
    final filters = StopFilter.of([...buses, replacement, tram, rerA, metro1]);

    expect([for (final filter in filters) filter.line?.id ?? filter.key], [metro1.id, rerA.id, tram.id, StopFilter.busesKey, replacement.id]);
    expect(filters[3].ids, {for (final line in buses) line.id});
    expect(filters[1].ids, {rerA.id});
  });

  test('a few buses each their own; a bus stop its buses each; a single line nothing to choose', () {
    expect([for (final filter in StopFilter.of([metro1, bus('38'), bus('47')])) filter.line?.id], [metro1.id, 'B38', 'B47']);
    final busStop = [for (final name in ['73', '144', '158', '159', '160', '174']) bus(name)];
    expect(StopFilter.of(busStop), hasLength(6));
    expect(StopFilter.of([bus('38')]), isEmpty);
  });
}
