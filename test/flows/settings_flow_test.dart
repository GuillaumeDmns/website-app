import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:website_app/app/router.dart';
import 'package:website_app/app/routes.dart';
import 'package:website_app/core/map/map_overlay.dart';
import 'package:website_app/core/platform/notification_access.dart';
import 'package:website_app/core/telemetry/statistics.dart';
import 'package:website_app/features/journey/journey_preferences.dart';
import 'package:website_app/features/journey/journey_request.dart';
import 'package:website_app/l10n/l10n.dart';

import '../support/standard_backend.dart';
import '../support/test_app.dart';

class _Notifications extends NotificationAccess {
  _Notifications(this._on);

  bool? _on;
  int asked = 0;

  @override
  Future<bool?> enabled() async => _on;

  @override
  Future<NotificationAnswer> ask() async {
    asked++;
    _on = true;
    return NotificationAnswer.granted;
  }
}

/// The settings page (audit R1): every setting of the app in one place, from the account sheet
void main() {
  ProviderContainer containerOf(WidgetTester tester) => ProviderScope.containerOf(tester.element(find.byType(MaterialApp)));

  testWidgets('the journeys, the notifications and the statistics, each kept as chosen', (tester) async {
    final notifications = _Notifications(false);
    final store = await pumpApp(tester, standardBackend(), overrides: [notificationAccessProvider.overrideWithValue(notifications)]);
    await tapOn(tester, find.byTooltip(currentL10n.account));
    await tapOn(tester, find.text(currentL10n.settingsTitle));
    expect(containerOf(tester).read(routerLocationProvider), Routes.settings);

    // The walking speed and step-free journeys: the next searches apply them, as chosen under the search
    await tapOn(tester, find.text(WalkingSpeed.slow.label));
    await tapOn(tester, find.widgetWithText(SwitchListTile, currentL10n.wheelchairJourneys));
    final preferences = containerOf(tester).read(journeyPreferencesProvider);
    expect((preferences.walkingSpeed, preferences.wheelchair), (WalkingSpeed.slow, true));
    expect(await store.readJson('journey_preferences'), {'wheelchair': true, 'walk': 'SLOW'});

    // Off: turned on from here
    expect(find.text(currentL10n.settingsNotificationsOff), findsOneWidget);
    await tapOn(tester, find.text(currentL10n.settingsNotificationsOff));
    expect(notifications.asked, 1);
    expect(find.text(currentL10n.settingsNotificationsOn), findsOneWidget);

    // The statistics: refused here as on the privacy page, which says what they are
    await tester.scrollUntilVisible(find.text(currentL10n.settingsStatisticsWhat), 200, scrollable: find.byType(Scrollable).last);
    await tapOn(tester, find.widgetWithText(SwitchListTile, currentL10n.settingsStatisticsSwitch));
    expect(containerOf(tester).read(sendStatisticsProvider), isFalse);
    expect(await store.readJson('send_statistics'), false);
    await tapOn(tester, find.text(currentL10n.settingsStatisticsWhat));
    expect(containerOf(tester).read(routerLocationProvider), Routes.privacy);

    await closeApp(tester);
  });

  testWidgets('no notifications row where nothing is known of them (not Android)', (tester) async {
    await pumpApp(tester, standardBackend(), overrides: [notificationAccessProvider.overrideWithValue(_Notifications(null))]);
    containerOf(tester).read(routerProvider).push(Routes.settings);
    await settle(tester);

    expect(find.text(currentL10n.settingsTitle), findsOneWidget);
    expect(find.text(currentL10n.settingsNotifications), findsNothing);

    await closeApp(tester);
  });

  testWidgets('the account page says the daily trips stay on the device', (tester) async {
    await pumpApp(tester, standardBackend(), refreshToken: 'refresh');
    containerOf(tester).read(routerProvider).push(Routes.account);
    await settle(tester);

    expect(find.textContaining(currentL10n.accountDeviceHint), findsOneWidget);

    await closeApp(tester);
  });
}
