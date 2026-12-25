import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:website_app/app/routes.dart';
import 'package:website_app/core/platform/share.dart';
import 'package:website_app/l10n/l10n.dart';

const _bridge = MethodChannel('com.guillaumedamiens.live_notification/bridge');

/// A page whose button exports [text] (tests run as Android)
Future<void> _pumpExport(WidgetTester tester, String text) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () => exportText(context, title: 'Traces', fileName: 'go-traces.json', text: text),
            child: const Text('Export'),
          ),
        ),
      ),
    ),
  );
}

/// The native side answering [method] with [answer] (a throw when it is an exception), the calls received
List<MethodCall> _mock(WidgetTester tester, MethodChannel channel, String method, Object? Function() answer) {
  final calls = <MethodCall>[];
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
    if (call.method != method) {
      return null;
    }
    calls.add(call);
    return answer();
  });
  addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null));
  return calls;
}

/// A page whose button shares `/lines/C01371`, with [text] over the link
Future<void> _pumpShare(WidgetTester tester, String? text) => tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => shareLink(context, title: 'Métro 1', location: '/lines/C01371', text: text),
              child: const Text('Share'),
            ),
          ),
        ),
      ),
    );

void main() {
  testWidgets('a link is shared under its title, then what is behind it when said; the link last, alone on its line', (tester) async {
    final shared = _mock(tester, _bridge, 'share', () => null);
    final url = Routes.webLink('/lines/C01371');
    for (final (text, expected) in [(null, 'Métro 1\n$url'), ('18:12 → 18:47\nDirection Nation', 'Métro 1\n18:12 → 18:47\nDirection Nation\n$url')]) {
      await _pumpShare(tester, text);
      await tester.tap(find.text('Share'));
      await tester.pump();
      expect(shared.last.arguments, {'title': 'Métro 1', 'text': expected});
    }
  });

  testWidgets('without a share sheet, what is said is copied with the link; a link alone as it is', (tester) async {
    _mock(tester, _bridge, 'share', () => throw PlatformException(code: 'error'));
    final copied = _mock(tester, SystemChannels.platform, 'Clipboard.setData', () => null);
    final url = Routes.webLink('/lines/C01371');
    for (final (text, expected) in [(null, url), ('18:12 → 18:47', 'Métro 1\n18:12 → 18:47\n$url')]) {
      await _pumpShare(tester, text);
      await tester.tap(find.text('Share'));
      await tester.pump();
      expect((copied.last.arguments as Map)['text'], expected);
    }
  });

  testWidgets('an export goes to the share sheet with its file name, the native side sharing it as a file', (tester) async {
    final shared = _mock(tester, _bridge, 'share', () => null);
    await _pumpExport(tester, '[{"id": "a"}]');

    await tester.tap(find.text('Export'));
    await tester.pump();

    expect(shared.single.arguments, {'title': 'Traces', 'text': '[{"id": "a"}]', 'fileName': 'go-traces.json'});
    expect(find.byType(SnackBar), findsNothing);
  });

  testWidgets('an export the share sheet and the clipboard both refuse says so', (tester) async {
    // A GO trace of 1.4 MB: Android refuses it to the share sheet and to the clipboard (TransactionTooLargeException)
    _mock(tester, _bridge, 'share', () => throw PlatformException(code: 'error', message: 'TransactionTooLargeException'));
    final copied = _mock(tester, SystemChannels.platform, 'Clipboard.setData', () => throw PlatformException(code: 'error'));
    await _pumpExport(tester, 'x' * 1400000);

    await tester.tap(find.text('Export'));
    await tester.pump();

    expect(copied, hasLength(1));
    expect(find.text(currentL10n.exportFailed), findsOneWidget);
    expect(find.text(currentL10n.exportCopied), findsNothing);
  });

  testWidgets('an export the share sheet refuses is copied', (tester) async {
    _mock(tester, _bridge, 'share', () => throw PlatformException(code: 'error'));
    final copied = _mock(tester, SystemChannels.platform, 'Clipboard.setData', () => null);
    await _pumpExport(tester, 'trace');

    await tester.tap(find.text('Export'));
    await tester.pump();

    expect((copied.single.arguments as Map)['text'], 'trace');
    expect(find.text(currentL10n.exportCopied), findsOneWidget);
  });

  testWidgets('the files handed over are forgotten with the account; nothing to do elsewhere than on Android', (tester) async {
    final cleared = _mock(tester, _bridge, 'clearExports', () => null);
    await clearExports();
    expect(cleared, hasLength(1));

    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    await clearExports();
    debugDefaultTargetPlatformOverride = null;
    expect(cleared, hasLength(1));

    // An app without that method: no error
    _mock(tester, _bridge, 'clearExports', () => throw MissingPluginException());
    await clearExports();
  });
}
