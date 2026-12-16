import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../tool/legal_pages.dart';

/// The legal notice and the account deletion's steps as plain web pages (tool/legal_pages.dart): the addresses given to
/// the Play Store, which Google reads without JavaScript
void main() {
  final arbs = {'fr': readArb('fr'), 'en': readArb('en')};
  final pages = legalPages(arbs);

  test("the pages are written from the app's texts: run dart run tool/legal_pages.dart after changing them", () {
    for (final MapEntry(key: path, value: html) in pages.entries) {
      expect(File(path).readAsStringSync(), html, reason: '$path is out of date: dart run tool/legal_pages.dart');
    }
  });

  test('the privacy policy has every part of the app\'s page, in French then English, and links the deletion steps', () {
    final page = pages[privacyPath]!;
    expect(page, contains("<title>Mentions légales et confidentialité · Nav'</title>"));
    for (final language in ['fr', 'en']) {
      final arb = arbs[language]!;
      expect(page, contains('<section id="$language" lang="$language">'));
      for (final key in ['privacyPublisherTitle', 'privacyHostTitle', 'privacyDataTitle', 'privacyRightsTitle']) {
        expect(page, contains('<h2>${arb[key]}</h2>'), reason: '$language $key');
      }
      // The texts without an address in them, as the app shows them
      for (final key in ['privacyHost', 'privacyLocation', 'privacyNoTracking', 'privacyLegalBases']) {
        expect(page, contains(arb[key]!.replaceAll('"', '&quot;')), reason: '$language $key');
      }
    }
    expect(page, contains('<a href="mailto:contact@guillaumedamiens.com">contact@guillaumedamiens.com</a>'));
    expect(page, contains('<a href="delete-account.html">'));
  });

  test("the deletion page names the app, gives the steps with the app's own buttons, what is deleted and what remains", () {
    final page = pages[accountDeletionPath]!;
    expect(page, contains("<title>Supprimer votre compte Nav'</title>"));
    expect(page, contains('Guillaume Damiens'));
    for (final language in ['fr', 'en']) {
      for (final key in ['accountTitle', 'accountExport', 'accountDelete', 'accountDeleteConfirm']) {
        expect(page, contains(arbs[language]![key]!), reason: '$language $key');
      }
    }
    expect(RegExp('<ol>').allMatches(page), hasLength(2));
    expect(page, contains('14'));
    expect(page, contains('<a href="mailto:contact@guillaumedamiens.com">'));
    expect(page, contains('<a href="privacy.html">'));
  });
}
