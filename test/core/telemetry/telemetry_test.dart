import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:website_app/core/config.dart';
import 'package:website_app/core/telemetry/device.dart';
import 'package:website_app/core/telemetry/statistics.dart';
import 'package:website_app/core/telemetry/telemetry.dart';

import '../../support/memory_store.dart';

void main() {
  group('Telemetry', () {
    test('adds up features, errors and timings into the batch the backend reads', () {
      final telemetry = Telemetry((_) async {});
      telemetry
        ..feature('stop')
        ..feature('stop')
        ..feature('journey')
        ..error(const FormatException('Châtelet'), StackTrace.fromString('#0 f (package:website_app/features/stops/stop_screen.dart:42:7)'))
        ..error(const FormatException('Nation'), StackTrace.fromString('#0 f (package:website_app/features/stops/stop_screen.dart:42:7)'))
        ..timing('departures', const Duration(milliseconds: 320));

      expect(telemetry.batch, {
        'features': {'stop': 2, 'journey': 1},
        'errors': [
          // Never the message: it may hold what the user typed or a place
          {'kind': 'FormatException', 'where': 'features/stops/stop_screen.dart:42', 'count': 2},
        ],
        'timings': {
          'departures': [320],
        },
      });
    });

    test('sent, the counts are forgotten; what is counted meanwhile stays', () async {
      late Telemetry telemetry;
      final sent = <Map<String, dynamic>>[];
      telemetry = Telemetry((batch) async {
        sent.add(batch);
        telemetry.feature('line');
      });
      telemetry.feature('stop');

      await telemetry.flush();

      expect(sent.single['features'], {'stop': 1});
      expect(telemetry.batch['features'], {'line': 1});
    });

    test('kept for the next time when the server is out of reach, and nothing sent when empty', () async {
      var calls = 0;
      final telemetry = Telemetry((_) async {
        calls++;
        throw Exception('offline');
      });
      await telemetry.flush();
      expect(calls, 0);

      telemetry.timing('journey', const Duration(seconds: 2));
      await telemetry.flush();

      expect(calls, 1);
      expect(telemetry.batch['timings'], {
        'journey': [2000],
      });
    });

    test('turned off by the user, counts nothing, sends nothing and forgets what it had', () async {
      var on = true;
      var calls = 0;
      final telemetry = Telemetry((_) async => calls++, enabled: () => on);
      telemetry.feature('stop');
      on = false;
      telemetry
        ..feature('line')
        ..error(StateError('x'), null)
        ..timing('journey', const Duration(seconds: 1));

      await telemetry.flush();

      expect(calls, 0);
      expect(telemetry.isEmpty, isTrue);
    });

    test('capped like the backend', () {
      final telemetry = Telemetry((_) async {});
      for (var i = 0; i < Telemetry.maxCount + 5; i++) {
        telemetry.feature('map');
      }
      for (var i = 0; i < Telemetry.maxEntries + 5; i++) {
        telemetry.feature('feature$i');
      }
      final features = telemetry.batch['features'] as Map<String, int>;
      expect(features['map'], Telemetry.maxCount);
      expect(features.length, Telemetry.maxEntries);
    });
  });

  test("an error's type and the first place of the app's code, on the VM and the web", () {
    expect(errorKind(StateError('x')), 'StateError');
    expect(errorKind(<int>[]), 'List<int>');
    expect(
      appFrame(StackTrace.fromString('#0 Foo.bar (package:flutter/src/widgets/framework.dart:10:2)\n'
          '#1 StopScreen.build (package:website_app/features/stops/stop_screen.dart:94:5)')),
      'features/stops/stop_screen.dart:94',
    );
    expect(appFrame(StackTrace.fromString('packages/website_app/core/api/mobility_api.dart 22:7  stopDepartures')), 'core/api/mobility_api.dart:22');
    expect(appFrame(StackTrace.fromString('main.dart.js 1:2345')), 'unknown');
    expect(appFrame(null), 'unknown');
  });

  test('the feature of a page, never its stop or line', () {
    expect(featureOfLocation('/stops/IDFM:71264'), 'stop');
    expect(featureOfLocation('/stops/IDFM:71264/timetable?line=C01371'), 'stop');
    expect(featureOfLocation('/lines/C01371'), 'line');
    expect(featureOfLocation('/journey?from=here&to=IDFM:71264'), 'journey');
    expect(featureOfLocation('/journey/detail?from=here'), isNull);
    expect(featureOfLocation('/go'), 'go');
    expect(featureOfLocation('/search'), 'search');
    expect(featureOfLocation('/traffic'), 'traffic');
    expect(featureOfLocation('/'), isNull);
    expect(featureOfLocation('/about'), isNull);
  });

  test('the system with its major version, the kind of device from its screen', () {
    expect(osTag('android', '16'), 'android-16');
    expect(osTag('ios', '26.1.2'), 'ios-26');
    expect(osTag('linux', ''), 'linux');
    expect(deviceKind(platform: TargetPlatform.android, web: false, shortestSide: 412), 'phone');
    expect(deviceKind(platform: TargetPlatform.android, web: false, shortestSide: 800), 'tablet');
    expect(deviceKind(platform: TargetPlatform.linux, web: false, shortestSide: 400), 'desktop');
    expect(deviceKind(platform: TargetPlatform.android, web: true, shortestSide: 900), 'desktop');
    expect(deviceKind(platform: TargetPlatform.iOS, web: true, shortestSide: 390), 'phone');
  });

  test('every request says the system and the kind of device once known', () {
    addTearDown(() {
      AppConfig.os = null;
      AppConfig.device = null;
    });
    expect(AppConfig.clientHeaders.containsKey('X-App-OS'), isFalse);

    AppConfig.os = 'android-16';
    AppConfig.device = 'phone';

    expect(AppConfig.clientHeaders, containsPair('X-App-OS', 'android-16'));
    expect(AppConfig.clientHeaders, containsPair('X-App-Device', 'phone'));
  });

  test('the statistics are sent until the user turns them off, the system and kind of device with them', () async {
    final store = MemoryStore();
    expect(await loadSendStatistics(store), isTrue);
    await store.writeJson('send_statistics', false);
    expect(await loadSendStatistics(store), isFalse);

    AppConfig.os = 'android-16';
    AppConfig.device = 'phone';
    addTearDown(() {
      AppConfig.os = AppConfig.device = null;
      AppConfig.sendStatistics = true;
    });
    expect(AppConfig.clientHeaders.keys, containsAll(['X-App-Platform', 'X-App-Version', 'X-App-OS', 'X-App-Device']));
    AppConfig.sendStatistics = false;
    expect(AppConfig.clientHeaders.keys, unorderedEquals(['X-App-Platform', 'X-App-Version']));
  });
}
