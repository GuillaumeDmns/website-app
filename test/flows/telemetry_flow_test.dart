import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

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
}
