import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:website_app/app/router.dart';
import 'package:website_app/app/routes.dart';
import 'package:website_app/core/config.dart';
import 'package:website_app/l10n/l10n.dart';

import '../support/standard_backend.dart';
import '../support/test_app.dart';

/// What the app reports of its own use: counts only, sent when it leaves the screen
void main() {
  testWidgets('a stop opened is counted, with how long its departures took, and sent when the app is hidden', (tester) async {
    final backend = standardBackend()..post('/api/v2/telemetry', null, status: 204);
    await pumpApp(tester, backend);
    await tapOn(tester, find.text('Châtelet'));
    expect(backend.requestsTo('/api/v2/telemetry'), isEmpty);

    tester.binding
      ..handleAppLifecycleStateChanged(AppLifecycleState.inactive)
      ..handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    await settle(tester);

    final batch = backend.requestsTo('/api/v2/telemetry', method: 'POST').single.data as Map<String, dynamic>;
    expect(batch['features'], {'stop': 1});
    expect((batch['timings'] as Map)['departures'], isNotEmpty);
    // Nothing that tells which stop
    expect(batch.toString(), isNot(contains('IDFM:')));
    expect(batch.toString(), isNot(contains('Châtelet')));

    tester.binding
      ..handleAppLifecycleStateChanged(AppLifecycleState.inactive)
      ..handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await closeApp(tester);
  });

  testWidgets('turned off on the privacy page, nothing is counted nor sent, not even the system of the device', (tester) async {
    AppConfig.os = 'android-16';
    AppConfig.device = 'phone';
    addTearDown(() => AppConfig.os = AppConfig.device = null);
    final backend = standardBackend()..post('/api/v2/telemetry', null, status: 204);
    final store = await pumpApp(tester, backend);
    expect(backend.requestsTo('/api/v2/nearby/departures').last.headers['X-App-OS'], 'android-16');

    await tapOn(tester, find.byTooltip(currentL10n.account));
    await tapOn(tester, find.text(currentL10n.about));
    await tapOn(tester, find.text(currentL10n.privacy));
    await tapOn(tester, find.widgetWithText(SwitchListTile, currentL10n.privacyStatisticsSwitch));
    expect(tester.widget<SwitchListTile>(find.byType(SwitchListTile)).value, isFalse);
    // Kept for the next starts
    expect(await store.readJson('send_statistics'), false);

    // Pages opened after that and before (the stop's departures timed at start-up) are forgotten
    // The page's back button scrolled away with it
    ProviderScope.containerOf(tester.element(find.byType(MaterialApp))).read(routerProvider).go(Routes.home);
    await settle(tester);
    final before = backend.requests.length;
    await tapOn(tester, find.text('Châtelet'));
    tester.binding
      ..handleAppLifecycleStateChanged(AppLifecycleState.inactive)
      ..handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    await settle(tester);

    expect(backend.requestsTo('/api/v2/telemetry'), isEmpty);
    final after = backend.requests.skip(before).toList();
    expect(after, isNotEmpty);
    for (final request in after) {
      expect(request.headers.keys, isNot(contains('X-App-OS')));
      expect(request.headers.keys, isNot(contains('X-App-Device')));
      // Still needed for the minimum versions
      expect(request.headers['X-App-Platform'], isNotNull);
    }

    tester.binding
      ..handleAppLifecycleStateChanged(AppLifecycleState.inactive)
      ..handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await closeApp(tester);
  });
}
