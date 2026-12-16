// The legal notice and the account deletion's steps as plain web pages, from the app's own texts (lib/l10n), French
// then English: web/legal/privacy.html and web/legal/delete-account.html, served by nginx as they are
// (app.guillaumedamiens.com/legal/…). They are the addresses given to the Play Store (privacy policy, account and data
// deletion), which must be readable without JavaScript: the app's /privacy page is drawn on a canvas, and its /account
// page shows the welcome pages to a first visitor.
//
//   dart run tool/legal_pages.dart
//
// after a change of the privacy texts (test/legal_pages_test.dart fails until then). Plain Dart, no Flutter.
import 'dart:convert';
import 'dart:io';

/// What the pages say that the app doesn't, per language; `{key}` is the app's text of that key (a button, a page)
const _pageTexts = <String, Map<String, String>>{
  'fr': {
    'otherLanguage': 'English version',
    'app': "Application Nav', les transports d'Île-de-France en temps réel : sur Android (com.guillaumedamiens.app) et "
        'sur le web (app.guillaumedamiens.com).',
    'statisticsNote': "Dans l'app, l'interrupteur « {privacyStatisticsSwitch} » se trouve sous ce paragraphe (page "
        '« {privacy} ») et dans les {settingsTitle}.',
    'deletionLink': 'Supprimer votre compte : la marche à suivre',
    'deletionTitle': "Supprimer votre compte Nav'",
    'deletionIntro': "Nav', l'app de transports d'Île-de-France de Guillaume Damiens, s'utilise sans compte. Un compte, "
        'créé avec Google, garde vos favoris sur tous vos appareils : vous pouvez le supprimer vous-même, à tout moment, '
        'sans nous écrire.',
    'stepsTitle': "Dans l'app",
    'step1': "Ouvrez Nav' sur Android, ou app.guillaumedamiens.com dans un navigateur, connecté au compte à supprimer.",
    'step2': "Touchez l'icône de votre compte, au bout de la barre de recherche de l'accueil, puis « {accountTitle} ».",
    'step3': '« {accountExport} » vous donne d\'abord une copie de vos données, si vous le souhaitez.',
    'step4': 'Touchez « {accountDelete} », puis confirmez avec « {accountDeleteConfirm} ».',
    'deletedTitle': 'Ce qui est supprimé',
    'deleted': 'Immédiatement et définitivement, sur le serveur : votre compte (identifiant Google, adresse e-mail, '
        'prénom) et vos favoris, dont Maison et Travail.',
    'keptTitle': 'Ce qui reste',
    'kept': 'Les journaux techniques du serveur (adresse IP, heure, page demandée), effacés au bout de 14 jours ; les '
        "statistiques anonymes, qui ne sont rattachées à personne. Les trajets du quotidien et la disposition de l'accueil "
        "restent sur votre appareil : désinstaller l'app ou effacer ses données les supprime.",
    'partialTitle': 'Supprimer une partie de vos données',
    'partial': "Sans supprimer le compte : retirez un favori dans l'app, il est effacé du serveur ; coupez les "
        'statistiques anonymes dans les {settingsTitle}.',
    'noAccessTitle': "Sans accès à l'app",
    'noAccess': "Écrivez à contact@guillaumedamiens.com depuis l'adresse e-mail du compte : il sera supprimé sous un "
        'mois.',
  },
  'en': {
    'otherLanguage': 'Version française',
    'app': "The Nav' app, Île-de-France public transport in real time: on Android (com.guillaumedamiens.app) and on "
        'the web (app.guillaumedamiens.com).',
    'statisticsNote': 'In the app, the "{privacyStatisticsSwitch}" switch is under this paragraph ("{privacy}" page) '
        'and in the {settingsTitle}.',
    'deletionLink': 'Delete your account: how to',
    'deletionTitle': "Delete your Nav' account",
    'deletionIntro': "Nav', Guillaume Damiens' app for Île-de-France public transport, works without an account. An "
        'account, created with Google, keeps your favorites on all your devices: you can delete it yourself, at any time, '
        'without writing to us.',
    'stepsTitle': 'In the app',
    'step1': "Open Nav' on Android, or app.guillaumedamiens.com in a browser, signed in to the account to delete.",
    'step2': 'Tap your account icon, at the end of the home page\'s search bar, then "{accountTitle}".',
    'step3': '"{accountExport}" first gives you a copy of your data, if you wish.',
    'step4': 'Tap "{accountDelete}", then confirm with "{accountDeleteConfirm}".',
    'deletedTitle': 'What is deleted',
    'deleted': 'Immediately and for good, on the server: your account (Google identifier, email address, first name) '
        'and your favorites, Home and Work included.',
    'keptTitle': 'What remains',
    'kept': "The server's technical logs (IP address, time, requested page), erased after 14 days; the anonymous "
        'statistics, which refer to no one. Your daily trips and the home page layout stay on your device: uninstalling '
        'the app or clearing its data deletes them.',
    'partialTitle': 'Delete part of your data',
    'partial': 'Without deleting the account: remove a favorite in the app, it is erased from the server; turn off the '
        'anonymous statistics in the {settingsTitle}.',
    'noAccessTitle': 'Without access to the app',
    'noAccess': 'Write to contact@guillaumedamiens.com from the account\'s email address: it will be deleted within a '
        'month.',
  },
};

const privacyPath = 'web/legal/privacy.html';
const accountDeletionPath = 'web/legal/delete-account.html';

/// The pages, by path, from the texts of each language (`lib/l10n/app_<language>.arb`)
Map<String, String> legalPages(Map<String, Map<String, String>> arbs) => {
      privacyPath: _page(arbs, "${arbs['fr']!['privacy']!} · Nav'", (t) => t('privacy'), _privacy),
      accountDeletionPath: _page(arbs, _pageTexts['fr']!['deletionTitle']!, (t) => t('deletionTitle'), _deletion),
    };

/// The texts of `lib/l10n/app_<language>.arb` (messages only, without their metadata)
Map<String, String> readArb(String language) {
  final json = jsonDecode(File('lib/l10n/app_$language.arb').readAsStringSync()) as Map<String, dynamic>;
  return {
    for (final entry in json.entries)
      if (!entry.key.startsWith('@')) entry.key: entry.value as String,
  };
}

typedef _Text = String Function(String key);

String _privacy(_Text t) => '''
<p class="lead">${t('app')}</p>
<h2>${t('privacyPublisherTitle')}</h2>
<p>${t('privacyPublisher')}</p>
<h2>${t('privacyHostTitle')}</h2>
<p>${t('privacyHost')}</p>
<h2>${t('privacyDataTitle')}</h2>
<p>${t('privacyGuest')}</p>
<p>${t('privacyAccount')}</p>
<p>${t('privacyLocation')}</p>
<p>${t('privacyStatistics')}</p>
<p class="note">${t('statisticsNote')}</p>
<p>${t('privacyWebVisits')}</p>
<p>${t('privacyNoTracking')}</p>
<p>${t('privacyServices')}</p>
<h2>${t('privacyRightsTitle')}</h2>
<p>${t('privacyLegalBases')}</p>
<p>${t('privacyRights')}</p>
<p><a href="delete-account.html">${t('deletionLink')}</a></p>
''';

String _deletion(_Text t) => '''
<p class="lead">${t('deletionIntro')}</p>
<h2>${t('stepsTitle')}</h2>
<ol>
<li>${t('step1')}</li>
<li>${t('step2')}</li>
<li>${t('step3')}</li>
<li>${t('step4')}</li>
</ol>
<h2>${t('deletedTitle')}</h2>
<p>${t('deleted')}</p>
<h2>${t('keptTitle')}</h2>
<p>${t('kept')}</p>
<h2>${t('partialTitle')}</h2>
<p>${t('partial')}</p>
<h2>${t('noAccessTitle')}</h2>
<p>${t('noAccess')}</p>
<p><a href="privacy.html">${t('privacy')}</a></p>
''';

/// [pageTitle]: the browser's (French, the page's language); [title]: each section's heading
String _page(Map<String, Map<String, String>> arbs, String pageTitle, String Function(_Text) title, String Function(_Text) body) {
  final sections = <String>[];
  for (final language in ['fr', 'en']) {
    final other = language == 'fr' ? 'en' : 'fr';
    // A text of the app, else one of the page's, with the app's texts it names; escaped, then its links
    String text(String key) {
      final raw = (_pageTexts[language]![key] ?? arbs[language]![key])!
          .replaceAllMapped(RegExp(r'\{(\w+)\}'), (match) => arbs[language]![match[1]!]!);
      return _links(_escape(raw));
    }

    sections.add('''
<section id="$language" lang="$language">
<p class="switch"><a href="#$other" hreflang="$other">${text('otherLanguage')}</a></p>
<h1>${title(text)}</h1>
${body(text)}</section>''');
  }
  return '''
<!DOCTYPE html>
<!-- Written by tool/legal_pages.dart from lib/l10n: change the texts there, then run it -->
<html lang="fr">
<head>
<meta charset="UTF-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>${_escape(pageTitle)}</title>
<link rel="icon" type="image/png" href="/favicon.png">
<style>
:root { color-scheme: light dark; --accent: #0f9d58; --muted: #5f6368; }
@media (prefers-color-scheme: dark) { :root { --accent: #5bd08f; --muted: #a8adb3; } }
body { font: 16px/1.6 system-ui, -apple-system, "Segoe UI", Roboto, sans-serif; max-width: 46rem; margin: 0 auto; padding: 1.5rem 1.25rem 3rem; }
h1 { font-size: 1.6rem; line-height: 1.25; margin: 0.25rem 0 1rem; }
h2 { font-size: 1.15rem; margin: 1.75rem 0 0.5rem; }
a { color: var(--accent); }
.lead { font-size: 1.05rem; }
.note, .switch { color: var(--muted); font-size: 0.9rem; }
.switch { text-align: right; margin: 0; }
section + section { border-top: 1px solid color-mix(in srgb, currentColor 20%, transparent); margin-top: 3rem; padding-top: 1.5rem; }
</style>
</head>
<body>
${sections.join('\n')}
</body>
</html>
''';
}

String _escape(String text) =>
    text.replaceAll('&', '&amp;').replaceAll('<', '&lt;').replaceAll('>', '&gt;').replaceAll('"', '&quot;');

/// The addresses of a text as links: the contact's mail, the CNIL, the web app
String _links(String html) => html
    .replaceAllMapped(RegExp(r'[\w.+-]+@[\w-]+\.[\w.]+\w'), (match) => '<a href="mailto:${match[0]}">${match[0]}</a>')
    .replaceAll('(cnil.fr)', '(<a href="https://www.cnil.fr">cnil.fr</a>)')
    .replaceAllMapped(RegExp(r'(?<![/\w.])app\.guillaumedamiens\.com(?![/\w])'),
        (match) => '<a href="https://app.guillaumedamiens.com">app.guillaumedamiens.com</a>');

void main() {
  final pages = legalPages({'fr': readArb('fr'), 'en': readArb('en')});
  for (final MapEntry(key: path, value: html) in pages.entries) {
    File(path)
      ..createSync(recursive: true)
      ..writeAsStringSync(html);
    stdout.writeln('Wrote $path');
  }
}
