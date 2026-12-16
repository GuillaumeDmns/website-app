import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:website_app/app/router.dart';
import 'package:website_app/app/routes.dart';
import 'package:website_app/core/config.dart';
import 'package:website_app/core/map/map_overlay.dart';
import 'package:website_app/features/about/contact.dart';
import 'package:website_app/l10n/l10n.dart';

import '../support/standard_backend.dart';
import '../support/test_app.dart';

/// Feedback to the publisher ("Nous écrire") and the legal notice's web addresses
void main() {
  ProviderContainer containerOf(WidgetTester tester) => ProviderScope.containerOf(tester.element(find.byType(MaterialApp)));

  testWidgets('"Nous écrire" opens the mail app, from the account sheet and from À propos, with what a bug report needs',
      (tester) async {
    final opened = <Uri>[];
    await pumpApp(tester, standardBackend(), overrides: [
      externalLinkLauncherProvider.overrideWithValue((uri) async {
        opened.add(uri);
        return true;
      }),
    ]);

    await tapOn(tester, find.byTooltip(currentL10n.account));
    await tapOn(tester, find.text(currentL10n.aboutContact));
    final mail = opened.single;
    expect((mail.scheme, mail.path), ('mailto', AppConfig.contactEmail));
    expect(mail.queryParameters['subject'], currentL10n.contactMailSubject);
    // Room for the user's words first, then the version (the same as À propos')
    final body = mail.queryParameters['body']!;
    expect(body, startsWith('\n\n\n'));
    expect(body, contains(currentL10n.contactMailDiagnosis));
    expect(body, contains(currentL10n.aboutDevBuild));
    expect(mail.toString(), isNot(contains('+')));

    // À propos: the button and the address, which can be copied
    await tapOn(tester, find.byTooltip(currentL10n.account));
    await tapOn(tester, find.text(currentL10n.about));
    expect(containerOf(tester).read(routerLocationProvider), Routes.about);
    expect(find.byWidgetPredicate((widget) => widget is SelectableText && widget.data == AppConfig.contactEmail), findsOneWidget);
    await tapOn(tester, find.text(currentL10n.aboutContact));
    expect(opened, hasLength(2));
    await closeApp(tester);
  });

  testWidgets('without a mail app, the address is copied and the snack bar says it', (tester) async {
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copied = (call.arguments as Map)['text'] as String?;
      }
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
    await pumpApp(tester, standardBackend(), overrides: [externalLinkLauncherProvider.overrideWithValue((uri) async => false)]);

    await tapOn(tester, find.byTooltip(currentL10n.account));
    await tapOn(tester, find.text(currentL10n.aboutContact));
    expect(copied, AppConfig.contactEmail);
    expect(find.text(currentL10n.contactAddressCopied), findsOneWidget);
    await closeApp(tester);
  });

  testWidgets("the legal notice's web pages open the app's own pages (Android opens the web app's links in the app)",
      (tester) async {
    await pumpApp(tester, standardBackend());
    final router = containerOf(tester).read(routerProvider);

    router.go(Routes.legalPrivacyPage);
    await settle(tester);
    expect(containerOf(tester).read(routerLocationProvider), Routes.privacy);
    expect(find.text(currentL10n.privacyLegalBases), findsOneWidget);

    router.go(Routes.legalAccountDeletionPage);
    await settle(tester);
    expect(containerOf(tester).read(routerLocationProvider), Routes.account);
    await closeApp(tester);
  });

  testWidgets('the privacy page opens from its web address before the welcome pages too', (tester) async {
    await pumpApp(tester, standardBackend(), onboardingDone: false);
    containerOf(tester).read(routerProvider).go(Routes.legalPrivacyPage);
    await settle(tester);
    expect(containerOf(tester).read(routerLocationProvider), Routes.privacy);
    await closeApp(tester);
  });
}
