import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:website_app/core/api/models.dart';
import 'package:website_app/core/utils/time_format.dart';
import 'package:website_app/features/journey/journey_share.dart';
import 'package:website_app/l10n/l10n.dart';

import '../../support/samples.dart';

/// What a shared journey says over its link
void main() {
  setUpAll(initializeDateFormatting);

  final start = DateTime.utc(2026, 12, 8, 17, 12);
  final now = start.subtract(const Duration(minutes: 10));
  DateTime at(int minutes) => start.add(Duration(minutes: minutes));
  String clock(int minutes) => formatClock(at(minutes));
  final byTrain = journey([
    walk(start, 480, to: point(chatelet)),
    transit(at(8), 600, line: rerA, from: chatelet, to: gareDeLyon).copyWith(headsign: 'Boissy-Saint-Léger'),
    transit(at(22), 300, line: metro1, from: gareDeLyon, to: nation),
    walk(at(27), 480, from: point(nation), to: address),
  ]);

  test("where it goes, never the sender's own position", () {
    useLocale(const Locale('fr'));
    final here = JourneyPoint(name: currentL10n.myLocation, lat: 48.86, lon: 2.34);
    final to = byTrain.sections.last.to!.name;
    expect(journeyShareTitle(journey([walk(start, 480, from: here, to: point(nation))])), 'Itinéraire vers Nation');
    expect(journeyShareTitle(journey([walk(start, 480, from: point(nation), to: here)])), 'Itinéraire Nation → Point sur la carte');
    expect(journeyShareTitle(journey([walk(start, 480, from: point(chatelet)), ...byTrain.sections.skip(1)])), 'Itinéraire Châtelet → $to');
  });

  test('its times, its lines in order, then the first train to catch', () {
    useLocale(const Locale('fr'));
    expect(journeyShareText(byTrain, now), '${clock(0)} → ${clock(35)} · RER A, métro 1\nDirection Boissy-Saint-Léger à ${clock(8)} depuis Châtelet');
    useLocale(const Locale('en'));
    expect(journeyShareText(byTrain, now), '${clock(0)} → ${clock(35)} · RER A, metro 1\nTowards Boissy-Saint-Léger at ${clock(8)} from Châtelet');
  });

  test('its day when it is another one; the first line keeps its capital, the buses replacing a train said so', () {
    useLocale(const Locale('fr'));
    final buses = journey([transit(start, 600), transit(at(15), 600, line: rerA.copyWith(replacement: true))]);
    expect(journeyShareText(buses, now).split('\n').first, '${clock(0)} → ${clock(25)} · Métro 1, bus de remplacement A');
    expect(journeyShareText(byTrain, now.subtract(const Duration(days: 1))), startsWith('demain, ${clock(0)} → '));
    final later = now.subtract(const Duration(days: 4));
    expect(journeyShareText(byTrain, later), startsWith('mar. 8 déc., ${clock(0)} → '));
  });

  test('the first train at the time its page prints: the planned one on time, the new one late', () {
    useLocale(const Locale('fr'));
    JourneyOption late(int seconds) =>
        journey([transit(at(8).add(Duration(seconds: seconds)), 600).copyWith(delay: seconds, realtime: true, headsign: 'Nation')]);
    expect(journeyShareText(late(70), now), endsWith('Direction Nation à ${clock(8)} depuis Châtelet'));
    expect(journeyShareText(late(240), now), endsWith('Direction Nation à ${clock(12)} depuis Châtelet'));
  });

  test('without public transport, how long and how far, on one line', () {
    useLocale(const Locale('fr'));
    // 35 min, 2.5 km
    expect(journeyShareText(journey([walk(start, 2100)]), now), '${formatDuration(2100)} à pied · ${formatDistance(2520)}');
    final byBike = JourneySection(
      kind: SectionKind.bike, departure: at(3), arrival: at(15), duration: 720, length: 3000,
      from: const JourneyPoint(name: 'Station Vélib Rivoli', lat: 48.86, lon: 2.34), //
    );
    expect(journeyShareText(journey([walk(start, 180), byBike]), now), 'Vélib · ${formatDuration(900)} · ${formatDistance(3216)}');
    expect(journeyShareText(journey([byBike.copyWith(from: address)]), now), 'Vélo · ${formatDuration(720)} · ${formatDistance(3000)}');
    useLocale(const Locale('en'));
    expect(journeyShareText(journey([walk(start, 2100)]), now), '${formatDuration(2100)} on foot · ${formatDistance(2520)}');
  });
}
