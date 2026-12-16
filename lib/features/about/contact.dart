import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/config.dart';
import '../../l10n/l10n.dart';
import 'about_screen.dart';

/// Opens a link outside the app (the mail app for a `mailto:`), false when nothing could
final externalLinkLauncherProvider = Provider<Future<bool> Function(Uri)>(
  (ref) => (uri) async {
    try {
      return await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (_) {
      return false;
    }
  },
);

/// The message to the publisher, ready in the user's mail app: the subject, and under the room left for their words,
/// what a bug report needs (the same details as "À propos", the user sees them and may delete them before sending)
Uri contactMailUri(AppLocalizations l10n, {String? server, String version = AppConfig.version, String build = AppConfig.build}) {
  final details = '${l10n.appTitle} ${appVersionLabel(l10n, version: version, build: build)} · ${appBuildDetails(l10n, server: server)}';
  final body = '\n\n\n--\n${l10n.contactMailDiagnosis}\n$details';
  // Percent-encoded by hand: Uri's query parameters write spaces as "+", which mail apps keep
  return Uri.parse('mailto:${AppConfig.contactEmail}'
      '?subject=${Uri.encodeComponent(l10n.contactMailSubject)}&body=${Uri.encodeComponent(body)}');
}

/// "Nous écrire": the mail app with [contactMailUri]; without one (a desktop with no mail client, a browser without a
/// mailto handler), the address copied, which the snack bar shows
Future<void> writeToUs(WidgetRef ref, ScaffoldMessengerState messenger, AppLocalizations l10n) async {
  final server = ref.read(serverVersionProvider).value;
  final opened = await ref.read(externalLinkLauncherProvider)(contactMailUri(l10n, server: server));
  if (!opened) {
    await Clipboard.setData(const ClipboardData(text: AppConfig.contactEmail));
    messenger.showSnackBar(SnackBar(content: Text(l10n.contactAddressCopied)));
  }
}
