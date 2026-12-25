import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import '../../app/routes.dart';
import '../../l10n/l10n.dart';
import 'browser_stub.dart' if (dart.library.js_interop) 'browser_web.dart' as browser;
import 'platforms.dart';

const _channel = MethodChannel('com.guillaumedamiens.live_notification/bridge');

/// Shares a link to [location] (a path of the app, e.g. `/stops/IDFM:71264`) on the web app: the system share sheet
/// on Android, iOS, macOS and in browsers that have one, else the link is copied. With a [text], what is behind the link is said too, copied with
/// it: the title, the text, then the link alone on its line.
Future<void> shareLink(BuildContext context, {required String title, required String location, String? text}) async {
  final url = Routes.webLink(location);
  final message = text == null ? url : '$title\n$text\n$url';
  final messenger = ScaffoldMessenger.maybeOf(context);
  var shared = false;
  if (kIsWeb) {
    shared = await browser.share(title, url, text: text);
  } else if (hasNativeBridge) {
    try {
      await _channel.invokeMethod<void>('share', {'title': title, 'text': text == null ? '$title\n$url' : message});
      shared = true;
    } catch (e) {
      debugPrint('Share failed: $e');
    }
  }
  if (shared) {
    return;
  }
  try {
    await Clipboard.setData(ClipboardData(text: message));
    messenger?.showSnackBar(SnackBar(content: Text(currentL10n.linkCopied)));
  } catch (e) {
    // Clipboard refused (some browsers): the link to select by hand
    if (context.mounted) {
      await showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(title),
          content: SelectableText(message),
          actions: [TextButton(onPressed: () => Navigator.pop(context), child: Text(context.l10n.close))],
        ),
      );
    }
  }
}

/// Forgets the files [exportText] handed over (Android, in the app's cache): the account's is not left behind it
Future<void> clearExports() async {
  if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) {
    return;
  }
  try {
    await _channel.invokeMethod<void>('clearExports');
  } catch (e) {
    debugPrint('Exports not cleared: $e');
  }
}

/// Hands [text] to the user as a file: the browser's download on the web, the share sheet on Android, iOS and macOS (to
/// save it or send it; Android shares the file [fileName], a text over 1 MB being refused by the system), else the
/// clipboard
Future<void> exportText(BuildContext context, {required String title, required String fileName, required String text}) async {
  final messenger = ScaffoldMessenger.maybeOf(context);
  if (kIsWeb && browser.download(fileName, text)) {
    return;
  }
  if (hasNativeBridge) {
    try {
      await _channel.invokeMethod<void>('share', {'title': title, 'text': text, 'fileName': fileName});
      return;
    } catch (e) {
      debugPrint('Share failed: $e');
    }
  }
  try {
    await Clipboard.setData(ClipboardData(text: text));
    messenger?.showSnackBar(SnackBar(content: Text(currentL10n.exportCopied)));
  } catch (e) {
    // Too big for the clipboard too (Android refuses over 1 MB)
    debugPrint('Copy failed: $e');
    messenger?.showSnackBar(SnackBar(content: Text(currentL10n.exportFailed)));
  }
}
