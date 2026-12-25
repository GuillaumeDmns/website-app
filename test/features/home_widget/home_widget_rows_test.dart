import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:website_app/core/api/models.dart';
import 'package:website_app/core/utils/time_format.dart';
import 'package:website_app/features/home_widget/home_widget_sync.dart';
import 'package:website_app/l10n/l10n.dart';

import '../../support/fake_home_widget.dart';
import '../../support/samples.dart';

void main() {
  setUp(() => useLocale(const Locale('fr')));

  final now = DateTime.utc(2026, 10, 22, 8, 10);
  DateTime at(int minutes) => now.add(Duration(minutes: minutes));

  test('one row per line and direction, soonest first: time, state, the following one', () {
    final rows = widgetRows(StopDepartures(
      stop: chatelet,
      realtimeAvailable: true,
      lines: [
        LineDepartures(line: bus38, destination: 'Gare de Lyon', departures: [departure(at(12), realtime: false)]),
        LineDepartures(line: metro1, destination: 'Nation', departures: [departure(at(3)), departure(at(9))]),
        LineDepartures(line: rerA, destination: 'Boissy', departures: [
          departure(at(1), status: DepartureStatus.cancelled),
          departure(at(6), aimed: at(4), status: DepartureStatus.delayed),
        ]),
      ],
    )).trimRight().split('\n');

    expect(rows, [
      '1|FFCD00|000000|${formatClock(at(3))}|Nation|metro|live|${formatClock(at(9))}',
      // The cancelled one left out
      'A|EB2132|FFFFFF|${formatClock(at(6))}|Boissy|rer|late|',
      '38|82C8E6|000000|${formatClock(at(12))}|Gare de Lyon|bus||',
    ]);
  });

  test('the separators never come from the data', () {
    final rows = widgetRows(StopDepartures(stop: chatelet, realtimeAvailable: true, lines: [
      LineDepartures(line: metro1, destination: 'A|B\nC', departures: [departure(at(3))]),
    ]));
    // A single row ends with a new line too
    expect(rows.endsWith('\n'), isTrue);
    expect(rows.trimRight().split('\n'), hasLength(1));
    expect(rows.trimRight().split('|'), hasLength(8));
    expect(rows, contains('A/B C'));
  });

  test('at most four rows; none without departures', () {
    final many = StopDepartures(stop: chatelet, realtimeAvailable: true, lines: [
      for (var i = 0; i < 6; i++) LineDepartures(line: metro1, destination: 'D$i', departures: [departure(at(i + 1))]),
      LineDepartures(line: rerA, destination: 'Nowhere', departures: const []),
    ]);
    expect(widgetRows(many).trimRight().split('\n'), hasLength(4));
    expect(widgetRows(StopDepartures(stop: chatelet, realtimeAvailable: true)), isEmpty);
  });

  test('the widget gets the stop, its rows and when they were written', () {
    final departures = StopDepartures(
      stop: chatelet,
      realtimeAvailable: true,
      lines: [LineDepartures(line: metro1, destination: 'Nation', departures: [departure(at(3))])],
    );

    final data = widgetData(departures, now);

    expect(data['stop_id'], chatelet.id);
    expect(data['stop_name'], chatelet.name);
    expect(data['departures_json'], widgetRows(departures));
    expect(data['departures_list'], isNull);
    expect(data['last_updated'], currentL10n.widgetUpdated(formatClock(now)));
    // iOS and macOS move to the following departure from it
    expect(DateTime.parse(data['updated_at']!), now);
  });

  test('without departures the widget says so', () {
    final data = widgetData(StopDepartures(stop: chatelet, realtimeAvailable: true, lines: const []), now);

    expect(data['departures_json'], isNull);
    expect(data['departures_list'], currentL10n.widgetNoDeparture);
  });

  test('iOS: departures kept for offline are dated from when they were kept', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final widget = FakeHomeWidget();
    await pushDeparturesToWidget(StopDepartures(stop: chatelet, realtimeAvailable: true, lines: const []), keptAt: now);

    expect(widget.data['updated_at'], now.toIso8601String());
    expect(widget.data['last_updated'], currentL10n.widgetUpdated(formatClock(now)));
  });
}
