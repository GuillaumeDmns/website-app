import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:website_app/core/api/api_providers.dart';
import 'package:website_app/core/api/mobility_api.dart';
import 'package:website_app/core/api/models.dart';
import 'package:website_app/core/utils/time_format.dart';
import 'package:website_app/features/home_widget/android_widgets.dart';
import 'package:website_app/l10n/l10n.dart';

import '../../support/fake_backend.dart';
import '../../support/fake_home_widget.dart';
import '../../support/samples.dart';
import '../../support/standard_backend.dart';
import '../../support/test_app.dart';
import '../../support/test_container.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => useLocale(const Locale('fr')));

  final now = DateTime.utc(2026, 11, 12, 8, 10);
  DateTime at(int minutes) => now.add(Duration(minutes: minutes));
  int seconds(int minutes) => at(minutes).millisecondsSinceEpoch ~/ 1000;

  StopDepartures chateletBoard() => StopDepartures(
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
      );

  test('one row per line and direction, soonest first, with the times of its departures and their state', () {
    final rows = androidWidgetRows(chateletBoard()).trimRight().split('\n');

    expect(rows, [
      '1|FFCD00|000000|metro|Nation|${seconds(3)}:l,${seconds(9)}:l',
      // The cancelled one left out
      'A|EB2132|FFFFFF|rer|Boissy|${seconds(6)}:d',
      '38|82C8E6|000000|bus|Gare de Lyon|${seconds(12)}:s',
    ]);
  });

  test('only the lines chosen for the widget, in all their directions', () {
    final board = chateletBoard().copyWith(lines: [
      ...chateletBoard().lines,
      LineDepartures(line: metro1, destination: 'La Défense', departures: [departure(at(4))]),
    ]);

    final rows = androidWidgetRows(board, lines: {metro1.id}).trimRight().split('\n');
    expect(rows, hasLength(2));
    expect(rows, everyElement(startsWith('1|')));
  });

  test("a line's one direction kept: its departures to any stop that way, a short train's end included (audit W1)", () {
    // Bécon's L: to Paris, or the other way with its several destinations
    final board = chateletBoard().copyWith(lines: [
      LineDepartures(line: metro1, destination: 'Nation', departures: [departure(at(3))]),
      LineDepartures(line: metro1, destination: 'Gare de Lyon', departures: [departure(at(5))]),
      LineDepartures(line: metro1, destination: 'La Défense (Grande Arche)', departures: [departure(at(4))]),
      LineDepartures(line: rerA, destination: 'Boissy', departures: [departure(at(6))]),
    ]);
    const east = WidgetDirection(id: 0, towards: ['Nation', 'Gare de Lyon', 'Reuilly - Diderot']);

    final rows = androidWidgetRows(board, lines: {metro1.id, rerA.id}, directions: {metro1.id: east}).trimRight().split('\n');
    expect(rows.map((row) => row.split('|')[4]), ['Nation', 'Gare de Lyon', 'Boissy']);
    // "La Défense (Grande Arche)" goes to "La Défense": the other way, by the first words
    expect(const WidgetDirection(id: 1, towards: ['La Défense']).goesTo('La Défense (Grande Arche)'), isTrue);
    expect(east.goesTo('Bastille'), isFalse);
  });

  test('a direction kept as the widget reads it back', () {
    const direction = WidgetDirection(id: 1, towards: ['Clichy - Levallois', 'Paris Saint-Lazare']);
    final entry = WidgetDirection.decode(direction.encode('C01740'))!;
    expect(entry.key, 'C01740');
    expect(entry.value.id, 1);
    expect(entry.value.towards, ['Clichy - Levallois', 'Paris Saint-Lazare']);
    expect(WidgetDirection.decode('C01740'), isNull);
  });

  test('the separators never come from the data; at most 8 rows', () {
    final rows = androidWidgetRows(StopDepartures(stop: chatelet, realtimeAvailable: true, lines: [
      LineDepartures(line: metro1, destination: 'A|B\nC', departures: [departure(at(3))]),
    ]));
    expect(rows.trimRight().split('|'), hasLength(6));
    expect(rows, contains('A/B C'));

    final many = StopDepartures(stop: chatelet, realtimeAvailable: true, lines: [
      for (var i = 0; i < 12; i++) LineDepartures(line: metro1, destination: 'D$i', departures: [departure(at(i + 1))]),
    ]);
    expect(androidWidgetRows(many).trimRight().split('\n'), hasLength(androidWidgetMaxRows));
  });

  test('with departures, what the widget says once they have all left: when they date from, a tap to refresh', () {
    final content = widgetContent(chateletBoard(), now);
    expect(content['rows'], isNotNull);
    expect(content['message'], isNull);
    // Not "Aucun départ prochainement": 11 hours later, the stop has departures, the widget has old ones
    expect(content['stale'], currentL10n.widgetStale(formatClock(now)));
    // Still to come but fetched long ago: when they date from, in its header (`NextDepartures.kt`)
    expect(content['updated_at'], '${now.millisecondsSinceEpoch}');
    expect(content['old'], currentL10n.dataFrom(formatClock(now)));
  });

  test('without departures the widget says so', () {
    final content = widgetContent(StopDepartures(stop: chatelet, realtimeAvailable: true), now);
    expect(content['rows'], isNull);
    expect(content['message'], currentL10n.widgetNoDeparture);
    expect(content['stale'], isNull);
    expect(content['updated'], formatClock(now));
  });

  test('a widget opens its stop, or the choice of its stop; nothing else', () {
    expect(widgetLaunchLocation(Uri.parse('guillaumedamiens://stop?id=IDFM:71264')), '/stops/IDFM%3A71264');
    expect(widgetLaunchLocation(Uri.parse('guillaumedamiens://widget?id=12')), '/widget/12');
    expect(widgetLaunchLocation(Uri.parse('guillaumedamiens://widget?id=x')), isNull);
    expect(widgetLaunchLocation(Uri.parse('guillaumedamiens://refreshdepartures')), isNull);
    expect(widgetLaunchLocation(null), isNull);
  });

  test('a launcher shortcut carries a location of the app, marked to open over the home page', () {
    expect(launchLink('/traffic'), 'guillaumedamiens://app/traffic?launch=1');
    final link = Uri.parse(launchLink('/journey?from=here&to=48.850000%2C2.350000&toName=Maison'));
    expect(link.path, '/journey');
    expect(link.queryParameters, {'from': 'here', 'to': '48.850000,2.350000', 'toName': 'Maison', 'launch': '1'});
    // As Android gives it to the router: its path and query
    expect(withoutLaunch(Uri.parse('/traffic?launch=1')), '/traffic');
    expect(Uri.parse(withoutLaunch(Uri.parse('/journey?from=here&to=48.850000%2C2.350000&toName=Maison&launch=1'))).queryParameters,
        {'from': 'here', 'to': '48.850000,2.350000', 'toName': 'Maison'});
    // The traffic page from a shortcut is a launch link, the plain link being the "Mes lignes" widget's
    expect(widgetLaunchLocation(Uri.parse('guillaumedamiens://app/traffic?launch=1')), isNull);
  });

  test('a place handed over by another app opens the journeys to it, or the search of its text', () {
    Map<String, String> journeyTo(String geo) {
      final location = Uri.parse(widgetLaunchLocation(Uri.parse(geo))!);
      expect(location.path, '/journey');
      return location.queryParameters;
    }

    expect(journeyTo('geo:48.8606,2.3376'), {'from': 'here', 'to': '48.860600,2.337600', 'toName': currentL10n.pointOnMap});
    expect(journeyTo('geo:48.8606,2.3376?z=17'), containsPair('to', '48.860600,2.337600'));
    expect(journeyTo('geo:48.8606,2.3376?q=Mus%C3%A9e+du+Louvre'), containsPair('toName', 'Musée du Louvre'));
    expect(journeyTo('geo:48.8606,2.3376;u=35'), containsPair('to', '48.860600,2.337600'));
    // Android's own forms: the position, and its name, in the query
    expect(journeyTo('geo:0,0?q=48.8606,2.3376(Louvre)'), {'from': 'here', 'to': '48.860600,2.337600', 'toName': 'Louvre'});
    expect(journeyTo('geo:0,0?q=48.8606,2.3376'), containsPair('toName', currentL10n.pointOnMap));

    final search = Uri.parse(widgetLaunchLocation(Uri.parse('geo:0,0?q=10+rue+de+Rivoli%2C+Paris'))!);
    expect(search.path, '/search');
    expect(search.queryParameters, {'q': '10 rue de Rivoli, Paris'});
    expect(widgetLaunchLocation(Uri.parse('geo:0,0')), isNull);
    expect(widgetLaunchLocation(Uri.parse('geo:0,0?q=')), isNull);
    expect(widgetLaunchLocation(Uri.parse('geo:912,2')), isNull);
  });

  test('each widget gets the departures of its own stop, fetched once per stop', () async {
    final widgets = FakeHomeWidget(widgetIds: [3, 4, 5], data: {
      'w3_stop_id': chatelet.id,
      'w3_stop_name': chatelet.name,
      'w4_stop_id': chatelet.id,
      'w4_stop_name': chatelet.name,
      'w4_filter': rerA.id,
      // Widget 5 has no stop yet
    });
    final backend = FakeBackend()
      ..on('GET', '/api/v2/stops/IDFM:70001/departures', (_) => FakeResponse(chateletBoard().toJson()));

    await refreshAndroidWidgets(MobilityApi(backend.dio()));

    expect(backend.requestsTo('/api/v2/stops/IDFM:70001/departures'), hasLength(1));
    expect(widgets.data['w3_rows']!.trimRight().split('\n'), hasLength(3));
    // Only the RER A
    expect(widgets.data['w4_rows']!.trimRight().split('\n'), [startsWith('A|')]);
    expect(widgets.data.keys.where((key) => key.startsWith('w5_')), isEmpty);
    expect(widgets.data['widgets_fetched_at'], isNotNull);
    expect(widgets.redraws, 1);
  });

  test('a widget changed while its departures are fetched: another stop, other lines, taken away', () async {
    late final FakeHomeWidget widgets;
    widgets = FakeHomeWidget(widgetIds: [3, 4, 5], data: {
      for (final id in [3, 4, 5]) ...{'w${id}_stop_id': chatelet.id, 'w${id}_stop_name': chatelet.name},
    });
    final backend = FakeBackend()
      ..on('GET', '/api/v2/stops/IDFM:70001/departures', (_) {
        widgets.data
          ..addAll({'w3_stop_id': gareDeLyon.id, 'w3_stop_name': gareDeLyon.name, 'w3_rows': 'its own\n'})
          ..['w4_filter'] = rerA.id
          ..removeWhere((key, _) => key.startsWith('w5_'));
        return FakeResponse(chateletBoard().toJson());
      });

    await refreshAndroidWidgets(MobilityApi(backend.dio()));

    // Never Châtelet's departures under the other stop's name
    expect(widgets.data['w3_rows'], 'its own\n');
    expect(widgets.data['w4_rows']!.trimRight().split('\n'), [startsWith('A|')]);
    // Nothing left behind for a widget no longer there
    expect(widgets.data.keys.where((key) => key.startsWith('w5_')), isEmpty);
  });

  testWidgets('the widgets are refreshed as the app leaves the screen, not over and over under the home page', (tester) async {
    FakeHomeWidget(widgetIds: [3], data: {'w3_stop_id': gareDeLyon.id, 'w3_stop_name': gareDeLyon.name});
    final backend = standardBackend()
      ..on('GET', '/api/v2/stops/${gareDeLyon.id}/departures', (_) => FakeResponse(chateletBoard().toJson()));
    int asked() => backend.requestsTo('/api/v2/stops/${gareDeLyon.id}/departures').length;
    void screen(List<AppLifecycleState> states) => states.forEach(tester.binding.handleAppLifecycleStateChanged);
    addTearDown(() => tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed));
    await pumpApp(tester, backend);

    await settle(tester, const Duration(minutes: 3));
    final atHome = asked();
    expect(atHome, lessThanOrEqualTo(1));

    screen(const [AppLifecycleState.inactive, AppLifecycleState.hidden, AppLifecycleState.paused]);
    await settle(tester);
    expect(asked(), atHome + 1);
    screen(const [AppLifecycleState.hidden, AppLifecycleState.inactive, AppLifecycleState.resumed]);
    await closeApp(tester);
  });

  test('the server cut after a refresh: the answer kept for offline is not taken for new departures', () async {
    final widgets = FakeHomeWidget(widgetIds: [3], data: {'w3_stop_id': chatelet.id});
    final backend = FakeBackend()
      ..on('GET', '/api/v2/stops/${chatelet.id}/departures', (_) => FakeResponse(chateletBoard().toJson()));
    final container = testContainer(backend);
    await refreshAndroidWidgets(container.read(widgetsApiProvider));
    final written = Map.of(widgets.data);
    expect(written, containsPair('w3_updated_at', isNotNull));
    final asked = backend.requestsTo('/api/v2/stops/${chatelet.id}/departures').length;

    backend.down = true;
    await Future<void>.delayed(const Duration(milliseconds: 5));
    await refreshAndroidWidgets(container.read(widgetsApiProvider));

    expect(widgets.data['w3_rows'], written['w3_rows']);
    expect(widgets.data['w3_updated_at'], written['w3_updated_at']);
    expect(widgets.data['widgets_fetched_at'], written['widgets_fetched_at']);
    expect(widgets.data['w3_updated'], startsWith(currentL10n.widgetFailedAt('')));
    // One request each time, and the app itself still has the answer kept
    expect(backend.requestsTo('/api/v2/stops/${chatelet.id}/departures'), hasLength(asked + 1));
    expect((await container.read(mobilityApiProvider).stopDepartures(chatelet.id, limit: 5)).stop.id, chatelet.id);
  });

  test("a widget's stop chosen offline: its departures are dated from when they were kept", () async {
    final widgets = FakeHomeWidget(widgetIds: [3]);
    await saveWidgetChoice(3, WidgetChoice(stopId: chatelet.id, stopName: chatelet.name), chateletBoard(), keptAt: now);

    expect(widgets.data['w3_updated_at'], '${now.millisecondsSinceEpoch}');
    expect(widgets.data['w3_updated'], formatClock(now));
    expect(widgets.data['widgets_fetched_at'], isNull);
  });

  test('a stop no longer known by the server: said after two answers in a row, its departures back with it', () async {
    final widgets = FakeHomeWidget(widgetIds: [3], data: {
      'w3_stop_id': chatelet.id,
      'w3_stop_name': chatelet.name,
      'w3_rows': 'old\n',
      'w3_stale': 'stale',
      'w3_updated_at': '1',
    });
    final backend = FakeBackend();
    const path = '/api/v2/stops/IDFM:70001/departures';
    void known(bool known) => backend.on('GET', path,
        (_) => known ? FakeResponse(chateletBoard().toJson()) : FakeResponse.problem(404, detail: 'Unknown stop'));
    Future<void> refresh() => refreshAndroidWidgets(MobilityApi(backend.dio()));

    // Once: an import may be under way
    known(false);
    await refresh();
    expect(widgets.data['w3_rows'], 'old\n');
    expect(widgets.data['w3_updated'], startsWith(currentL10n.widgetFailedAt('')));
    expect(widgets.data['w3_gone'], isNot('yes'));

    // Known again: the next one is a first one
    known(true);
    await refresh();
    expect(widgets.data['w3_gone'], isNull);
    known(false);
    await refresh();
    expect(widgets.data['w3_gone'], isNot('yes'));

    // No network says nothing of the stop
    backend.down = true;
    await refresh();
    expect(widgets.data['w3_gone'], isNot('yes'));
    backend.down = false;

    await refresh();
    expect(widgets.data['w3_gone'], 'yes');
    expect(widgets.data['w3_message'], currentL10n.widgetStopGone);
    for (final key in ['rows', 'stale', 'updated', 'updated_at', 'old']) {
      expect(widgets.data['w3_$key'], isNull, reason: key);
    }
    expect(widgets.data['widgets_fetched_at'], isNotNull);
    // The choice is kept
    expect(widgets.data['w3_stop_id'], chatelet.id);
    expect(widgets.data['w3_stop_name'], chatelet.name);

    known(true);
    await refresh();
    expect(widgets.data['w3_gone'], isNull);
    expect(widgets.data['w3_message'], isNull);
    expect(widgets.data['w3_rows']!.trimRight().split('\n'), hasLength(3));
  });

  test('the stop unreachable: the widgets keep their departures and say it failed', () async {
    final widgets = FakeHomeWidget(widgetIds: [3], data: {'w3_stop_id': chatelet.id, 'w3_rows': 'old\n', 'w3_updated': '08:00', 'widgets_tapped_at': '1'});
    final backend = FakeBackend()..down = true;

    await refreshAndroidWidgets(MobilityApi(backend.dio()));

    expect(widgets.data['w3_rows'], 'old\n');
    expect(widgets.data['w3_updated'], startsWith(currentL10n.widgetFailedAt('')));
    expect(widgets.data['widgets_fetched_at'], isNull);
    // Its refresh button is answered: "Actualisation…" goes
    expect(widgets.data, isNot(contains('widgets_tapped_at')));
  });
}
