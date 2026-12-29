import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:website_app/core/api/api_providers.dart';
import 'package:website_app/core/api/models.dart';
import 'package:website_app/core/auth/token_store.dart';
import 'package:website_app/features/home_widget/home_widget_sync.dart';
import 'package:website_app/l10n/l10n.dart';

import '../../support/fake_backend.dart';
import '../../support/fake_home_widget.dart';
import '../../support/samples.dart';

class _Backend extends FakeBackend {
  var closed = false;

  @override
  void close({bool force = false}) => closed = force;
}

/// The widgets' refresh in the background ends whatever the network does
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Backend backend;
  late TokenStore tokens;
  late FakeHomeWidget widgets;

  setUp(() async {
    useLocale(const Locale('fr'));
    FlutterSecureStorage.setMockInitialValues({});
    tokens = TokenStore();
    await tokens.saveGuest(const AuthTokens(jwt: 'guest', expiresIn: 86400));
    backend = _Backend()
      ..get('/api/v2/stops/${chatelet.id}/departures', StopDepartures(stop: chatelet, realtimeAvailable: true, lines: const []).toJson());
    widgets = FakeHomeWidget(widgetIds: [3], data: {'w3_stop_id': chatelet.id, 'w3_stop_name': chatelet.name, 'w3_rows': 'old\n'});
  });

  test('a server that never answers: given up on, the widget says it failed and keeps its departures', () async {
    backend.held = Completer();

    await refreshHomeWidget(backend.dio(), tokens, traffic: false, limit: const Duration(milliseconds: 20));

    expect(widgets.data['w3_updated'], startsWith(currentL10n.widgetFailedAt('')));
    expect(widgets.data['w3_rows'], 'old\n');
    expect(backend.closed, isTrue);
  });

  test('refreshed: its connections closed too', () async {
    await refreshHomeWidget(backend.dio(), tokens, traffic: false);

    expect(widgets.data['w3_updated'], isNot(startsWith(currentL10n.widgetFailedAt(''))));
    expect(backend.closed, isTrue);
  });

  test("the account signed out while its stop's departures come (iPhone): the widget stays without a stop", () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    widgets.data['stop_id'] = chatelet.id;
    await refreshHomeWidget(backend.dio(), tokens, traffic: false);
    expect(widgets.data['stop_name'], chatelet.name);

    backend.on('GET', '/api/v2/stops/${chatelet.id}/departures', (_) {
      widgets.data.removeWhere((key, _) => key.startsWith('stop_'));
      return FakeResponse(StopDepartures(stop: chatelet, realtimeAvailable: true, lines: const []).toJson());
    });
    await refreshHomeWidget(backend.dio(), tokens, traffic: false);

    expect(widgets.data.keys.where((key) => key.startsWith('stop_')), isEmpty);
  });

  test("Dart started before the widgets' side listens says it is ready again", () async {
    var tries = 0;
    await untilAnswered(() async {
      if (++tries < 3) {
        throw MissingPluginException();
      }
    }, every: Duration.zero);
    expect(tries, 3);
    // Nobody at all: not for ever
    await expectLater(untilAnswered(() async => throw MissingPluginException(), every: Duration.zero, tries: 2), throwsA(isA<MissingPluginException>()));
  });

  test("the app's clients give up on a server that accepts and never answers", () {
    expect(backendOptions().connectTimeout, const Duration(seconds: 10));
    expect(backendOptions().receiveTimeout, const Duration(seconds: 20));
  });
}
