import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../config.dart';
import '../storage/local_store.dart';

const _key = 'send_statistics';

/// Whether the app sends its anonymous statistics: the counts of [Telemetry] and the system and kind of device of every
/// request (`X-App-OS`, `X-App-Device`). On unless the user turned them off (privacy page): measuring without consent
/// is allowed for anonymous statistics as long as the user can object. Read before the app starts ([loadSendStatistics])
/// so that the first requests already follow it.
class SendStatisticsController extends Notifier<bool> {
  SendStatisticsController([this._initial = true]);

  final bool _initial;

  @override
  bool build() {
    AppConfig.sendStatistics = _initial;
    return _initial;
  }

  Future<void> set(bool on) async {
    AppConfig.sendStatistics = on;
    state = on;
    await ref.read(localStoreProvider).writeJson(_key, on);
  }
}

final sendStatisticsProvider = NotifierProvider<SendStatisticsController, bool>(SendStatisticsController.new);

/// The user's choice kept on the device: on when never made; off when the storage doesn't answer in time (better send
/// nothing than ignore a refusal)
Future<bool> loadSendStatistics([LocalStore? localStore]) async {
  try {
    final value = await (localStore ?? LocalStore()).readJson(_key).timeout(const Duration(seconds: 2));
    return value is bool ? value : true;
  } on TimeoutException {
    return false;
  }
}
