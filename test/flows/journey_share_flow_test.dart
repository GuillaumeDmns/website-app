import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:website_app/features/journey/widgets/journey_card.dart';
import 'package:website_app/l10n/l10n.dart';

import '../support/standard_backend.dart';
import '../support/test_app.dart';

/// A journey shared from its detail says its times, not only a link
void main() {
  testWidgets("sharing a journey's detail: from where to where, its times and lines, the first train, then the link", (tester) async {
    const bridge = MethodChannel('com.guillaumedamiens.live_notification/bridge');
    final shared = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(bridge, (call) async {
      if (call.method == 'share') {
        shared.add((call.arguments as Map)['text'] as String);
      }
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(bridge, null));
    await pumpApp(tester, standardBackend());
    await tapOn(tester, find.text('Châtelet'));
    await tapOn(tester, find.text(currentL10n.goThere));
    await tapOn(tester, find.byType(JourneyCard).first);
    await tapOn(tester, find.byTooltip(currentL10n.share));

    final [title, times, train, link] = shared.single.split('\n');
    // From here: where it goes alone
    expect(title, startsWith('Itinéraire vers '));
    expect(times, matches(RegExp(r'^(demain, )?\d\d:\d\d → \d\d:\d\d · Métro 1')));
    expect(train, matches(RegExp(r'^Direction .+ à \d\d:\d\d depuis Châtelet$')));
    expect(Uri.parse(link).path, '/journey/detail');

    await closeApp(tester);
  });
}
