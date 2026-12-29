import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:website_app/app/app.dart';
import 'package:website_app/app/router.dart';
import 'package:website_app/app/routes.dart';
import 'package:website_app/core/api/models.dart';
import 'package:website_app/core/widgets/line_badge.dart';
import 'package:website_app/features/home/home_screen.dart';
import 'package:website_app/features/home_widget/android_widgets.dart';
import 'package:website_app/features/home_widget/widget_setup_screen.dart';
import 'package:website_app/l10n/l10n.dart';

import '../support/android_text_scaler.dart';
import '../support/fake_backend.dart';
import '../support/fake_home_widget.dart';
import '../support/memory_store.dart';
import '../support/samples.dart';
import '../support/standard_backend.dart';
import '../support/test_app.dart';

class _FakeBridge implements WidgetBridge {
  _FakeBridge(this.allowed);

  bool allowed;
  int asked = 0;

  @override
  Future<bool> canShowTimeLeft() async => allowed;

  @override
  Future<void> askTimeLeft() async => asked++;
}

/// Android's home screen widget: its user chooses the stop it shows, then its lines if they want
void main() {
  late _FakeBridge bridge;
  setUp(() => widgetBridge = bridge = _FakeBridge(false));

  Finder lineChip(String lineId) => find.ancestor(
        of: find.byWidgetPredicate((widget) => widget is LineBadge && widget.line.id == lineId),
        matching: find.byType(FilterChip),
      );

  Future<void> open(WidgetTester tester, String location) async {
    ProviderScope.containerOf(tester.element(find.byType(MobilityApp))).read(routerProvider).go(location);
    await settle(tester);
  }

  testWidgets('a stop searched, one of its lines, saved for the widget', (tester) async {
    final widgets = FakeHomeWidget(widgetIds: [7]);
    final backend = standardBackend();
    await pumpApp(tester, backend);
    await open(tester, Routes.widgetSetup(7));
    expect(find.text(currentL10n.widgetSetupTitle), findsOneWidget);

    await tester.enterText(find.byType(TextField), 'chat');
    await settle(tester);
    // Stops only: no address nor place; never the user's position
    expect(find.text('10 Rue de Rivoli (Paris)'), findsNothing);
    expect(backend.requestsTo('/api/v2/search').last.queryParameters, isNot(contains('lat')));
    await tapOn(tester, find.text('Châtelet (Paris)'));

    // Its lines, all of them at first, as the widget will show them
    expect(find.text(currentL10n.widgetSetupLines), findsOneWidget);
    Finder preview(Finder what) => find.descendant(of: find.byType(WidgetPreview), matching: what);
    final requests = backend.requestsTo('/api/v2/stops/IDFM:70001/departures').length;
    expect(tester.widgetList<LineBadge>(preview(find.byType(LineBadge))).map((badge) => badge.line.id).toSet(), hasLength(greaterThan(1)));
    // Clock times: the widget can't be drawn every minute yet
    expect(preview(find.textContaining(RegExp(r'^\d\d:\d\d$'))), findsWidgets);
    expect(preview(find.textContaining(RegExp(r'min$'))), findsNothing);
    expect(tester.widget<FilterChip>(find.widgetWithText(FilterChip, currentL10n.widgetSetupAll)).selected, isTrue);
    await tapOn(tester, lineChip(metro1.id));
    expect(tester.widget<FilterChip>(find.widgetWithText(FilterChip, currentL10n.widgetSetupAll)).selected, isFalse);

    // The preview follows, without asking the departures again
    expect(tester.widgetList<LineBadge>(preview(find.byType(LineBadge))).map((badge) => badge.line.id).toSet(), {metro1.id});
    expect(backend.requestsTo('/api/v2/stops/IDFM:70001/departures'), hasLength(requests));

    // The time left needs Android's exact alarms: the page offers to allow them
    await tapOn(tester, find.text(currentL10n.widgetTimeLeftTitle));
    expect(bridge.asked, 1);

    await tapOn(tester, find.text(currentL10n.widgetSetupConfirm));
    expect(widgets.data['w7_stop_id'], 'IDFM:70001');
    expect(widgets.data['w7_stop_name'], 'Châtelet (Paris)');
    expect(widgets.data['w7_filter'], metro1.id);
    expect(widgets.data['w7_rows']!.trimRight().split('\n'), [startsWith('1|')]);
    expect(widgets.redraws, greaterThan(0));
    // Opened from the widget in the app: back to the home page
    expect(find.byType(HomeScreen), findsOneWidget);

    await closeApp(tester);
  });

  testWidgets('a favorite stop in one tap; the time left already shown says nothing', (tester) async {
    bridge.allowed = true;
    final widgets = FakeHomeWidget(widgetIds: [9]);
    final favorite = Favorite(id: -2, kind: FavoriteKind.stop, stopAreaId: chatelet.id, label: chatelet.name, stop: chatelet);
    await pumpApp(tester, standardBackend(), store: MemoryStore({'favorites': [favorite.toJson()]}));
    await open(tester, Routes.widgetSetup(9));

    expect(find.text(currentL10n.widgetSetupFavorites), findsOneWidget);
    await tapOn(tester, find.text(chatelet.name));
    expect(find.text(currentL10n.widgetTimeLeftTitle), findsNothing);
    expect(find.descendant(of: find.byType(WidgetPreview), matching: find.textContaining(RegExp(r'min$'))), findsWidgets);
    await tapOn(tester, find.text(currentL10n.widgetSetupConfirm));

    expect(widgets.data['w9_stop_id'], chatelet.id);
    // Every direction
    expect(widgets.data['w9_filter'], isNull);

    await closeApp(tester);
  });

  testWidgets('a widget whose stop no longer exists opens on the choice of another one', (tester) async {
    FakeHomeWidget(widgetIds: [9], data: {'w9_stop_id': 'IDFM:999', 'w9_stop_name': 'Ancien arrêt', 'w9_gone': 'yes'});
    await pumpApp(tester, standardBackend());
    await open(tester, Routes.widgetSetup(9));

    expect(find.text(currentL10n.widgetSetupTitle), findsOneWidget);
    expect(find.text('Ancien arrêt'), findsNothing);

    await closeApp(tester);
  });

  testWidgets("a line kept, one of its directions: the widget shows that way only (audit W1)", (tester) async {
    final widgets = FakeHomeWidget(widgetIds: [6]);
    final backend = standardBackend();
    StopRef ref(StopAreaSummary stop) => StopRef(id: stop.id, name: stop.name, lat: stop.lat, lon: stop.lon);
    const laDefense = StopRef(id: 'IDFM:70010', name: 'La Défense', lat: 48.892, lon: 2.238);
    // The metro 1 through Châtelet both ways
    backend.get('/api/v2/lines/C01371', LineDetail(line: metro1, directions: [
      LineDirection(directionId: 0, branches: [
        LineBranch(headsign: 'Château de Vincennes', tripCount: 120, stops: [laDefense, ref(chatelet), ref(gareDeLyon), ref(nation)]),
      ]),
      LineDirection(directionId: 1, branches: [
        LineBranch(headsign: 'La Défense', tripCount: 120, stops: [ref(nation), ref(gareDeLyon), ref(chatelet), laDefense]),
      ]),
    ]).toJson());
    final favorite = Favorite(id: -2, kind: FavoriteKind.stop, stopAreaId: chatelet.id, label: chatelet.name, stop: chatelet);
    await pumpApp(tester, backend, store: MemoryStore({'favorites': [favorite.toJson()]}));
    await open(tester, Routes.widgetSetup(6));
    await tapOn(tester, find.text(chatelet.name));

    // No direction to choose before a line is
    expect(find.text(currentL10n.widgetSetupBothWays), findsNothing);
    await tapOn(tester, lineChip(metro1.id));
    expect(tester.widget<ChoiceChip>(find.widgetWithText(ChoiceChip, currentL10n.widgetSetupBothWays)).selected, isTrue);
    await tapOn(tester, find.text(currentL10n.towards('Château de Vincennes')));
    await tapOn(tester, find.text(currentL10n.widgetSetupConfirm));

    expect(widgets.data['w6_filter'], metro1.id);
    final direction = WidgetDirection.decode(widgets.data['w6_directions']!)!;
    expect(direction.key, metro1.id);
    expect(direction.value.id, 0);
    expect(direction.value.towards, ['Château de Vincennes', gareDeLyon.name, nation.name]);
    // The standard board's metro 1 goes to Nation: shown
    expect(widgets.data['w6_rows'], startsWith('1|'));

    await closeApp(tester);
  });

  testWidgets('placed by the launcher: saving ends the system setup', (tester) async {
    final widgets = FakeHomeWidget(widgetIds: [4]);
    final favorite = Favorite(id: -2, kind: FavoriteKind.stop, stopAreaId: chatelet.id, label: chatelet.name, stop: chatelet);
    await pumpApp(tester, standardBackend(), store: MemoryStore({'favorites': [favorite.toJson()]}));
    await open(tester, Routes.widgetSetup(4, configure: true));

    await tapOn(tester, find.text(chatelet.name));
    await tapOn(tester, find.text(currentL10n.widgetSetupConfirm));
    expect(widgets.configureFinished, isTrue);

    await closeApp(tester);
  });

  testWidgets('reconfigured: it opens on the stop and lines it shows', (tester) async {
    FakeHomeWidget(widgetIds: [5], data: {'w5_stop_id': chatelet.id, 'w5_stop_name': 'Châtelet', 'w5_filter': metro1.id});
    await pumpApp(tester, standardBackend());
    await open(tester, Routes.widgetSetup(5, configure: true));

    expect(find.text(currentL10n.widgetSetupLines), findsOneWidget);
    expect(tester.widget<FilterChip>(lineChip(metro1.id)).selected, isTrue);
    // Another stop is a tap away
    await tapOn(tester, find.text(currentL10n.widgetSetupChange));
    expect(find.text(currentL10n.widgetSetupTitle), findsOneWidget);

    await closeApp(tester);
  });

  testWidgets('with a large text, the button keeps its name on one line, over the change of stop', (tester) async {
    FakeHomeWidget(widgetIds: [5], data: {'w5_stop_id': chatelet.id, 'w5_stop_name': 'Châtelet'});
    await pumpApp(tester, standardBackend(), textScaler: const AndroidTextScaler());
    await open(tester, Routes.widgetSetup(5));

    final confirm = tester.getRect(find.widgetWithText(FilledButton, currentL10n.widgetSetupConfirm));
    expect(tester.getRect(find.text(currentL10n.widgetSetupChange)).top, greaterThanOrEqualTo(confirm.bottom));
    expect(tester.takeException(), isNull);

    await closeApp(tester);
  });

  testWidgets('a line under two ids and modes (RER D: RATP and SNCF) is one chip, for both', (tester) async {
    final widgets = FakeHomeWidget(widgetIds: [8]);
    final backend = standardBackend();
    const sncfA = LineSummary(id: 'C99999', name: 'A', mode: TransportMode.transilien, color: 'EB2132', textColor: 'FFFFFF');
    const replacementA = LineSummary(id: 'C99998', name: 'A', mode: TransportMode.bus, color: 'EB2132', textColor: 'FFFFFF');
    backend.on('GET', '/api/v2/stops/IDFM:70001/departures', (_) => FakeResponse(StopDepartures(
          stop: chatelet,
          realtimeAvailable: true,
          lines: [
            LineDepartures(line: rerA, destination: 'Boissy', departures: [departure(DateTime.now().add(const Duration(minutes: 3)))]),
            LineDepartures(line: sncfA, destination: 'CERGY', departures: [departure(DateTime.now().add(const Duration(minutes: 5)))]),
            LineDepartures(line: metro1, destination: 'Nation', departures: [departure(DateTime.now().add(const Duration(minutes: 4)))]),
            // A replacement bus named after the RER: a line of its own, its mode beside its badge
            LineDepartures(line: replacementA, destination: 'BOISSY', departures: [departure(DateTime.now().add(const Duration(minutes: 6)))]),
          ],
        ).toJson()));
    await pumpApp(tester, backend);
    await open(tester, Routes.widgetSetup(8));
    await tester.enterText(find.byType(TextField), 'chat');
    await settle(tester);
    await tapOn(tester, find.text('Châtelet (Paris)'));

    expect(lineChip(rerA.id), findsOneWidget);
    expect(find.descendant(of: lineChip(replacementA.id), matching: find.text(TransportMode.bus.label)), findsOneWidget);
    await tapOn(tester, lineChip(rerA.id));
    await tapOn(tester, find.text(currentL10n.widgetSetupConfirm));
    expect(widgets.data['w8_filter']!.split('\n').toSet(), {rerA.id, sncfA.id});
    expect(widgets.data['w8_rows']!.trimRight().split('\n'), hasLength(2));

    await closeApp(tester);
  });

  testWidgets('a widget placed before the welcome pages were seen opens its setup, not them', (tester) async {
    FakeHomeWidget(widgetIds: [6]);
    await pumpApp(tester, standardBackend(), onboardingDone: false);
    await open(tester, Routes.widgetSetup(6, configure: true));
    expect(find.text(currentL10n.widgetSetupTitle), findsOneWidget);

    await closeApp(tester);
  });
}
