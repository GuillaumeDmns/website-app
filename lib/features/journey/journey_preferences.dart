import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/storage/local_store.dart';
import '../auth/auth_controller.dart';
import 'journey_request.dart';

/// What the traveller is, applied to every new journey search and kept on this device: step-free journeys and the
/// walking speed, kept as soon as they are chosen (the row under the search, the options sheet). Vélib and the modes
/// avoided are about one search and stay with it.
class JourneyPreferences {
  const JourneyPreferences({this.wheelchair = false, this.walkingSpeed = WalkingSpeed.normal});

  final bool wheelchair;
  final WalkingSpeed walkingSpeed;

  /// [request] with these options
  JourneyRequest apply(JourneyRequest request) => request.copyWith(wheelchair: wheelchair, walkingSpeed: walkingSpeed);

  JourneyPreferences copyWith({bool? wheelchair, WalkingSpeed? walkingSpeed}) =>
      JourneyPreferences(wheelchair: wheelchair ?? this.wheelchair, walkingSpeed: walkingSpeed ?? this.walkingSpeed);

  Map<String, dynamic> toJson() => {'wheelchair': wheelchair, 'walk': walkingSpeed.apiName};

  /// An older copy's `velib` is left out: Vélib was kept with them once
  factory JourneyPreferences.fromJson(Map<String, dynamic> json) => JourneyPreferences(
        wheelchair: json['wheelchair'] == true,
        walkingSpeed: WalkingSpeed.values.firstWhere((speed) => speed.apiName == json['walk'], orElse: () => WalkingSpeed.normal),
      );
}

class JourneyPreferencesController extends Notifier<JourneyPreferences> {
  static const _key = 'journey_preferences';

  /// Done once the device's copy is read: what opens a search as the app starts waits for it
  late Future<void> loaded;

  @override
  JourneyPreferences build() {
    // Reloaded when the session changes (the device copy is cleared at sign-out, kept from a guest at sign-in)
    ref.watch(authControllerProvider);
    loaded = _load();
    return const JourneyPreferences();
  }

  Future<void> _load() async {
    final json = await ref.read(localStoreProvider).readJson(_key);
    if (json is Map<String, dynamic>) {
      state = JourneyPreferences.fromJson(json);
    }
  }

  Future<void> _save(JourneyPreferences preferences) async {
    state = preferences;
    await ref.read(localStoreProvider).writeJson(_key, state.toJson());
  }

  /// Step-free journeys turned on or off under the search: the next searches too, until turned off
  Future<void> saveWheelchair(bool wheelchair) => _save(state.copyWith(wheelchair: wheelchair));

  /// The pace chosen in the options sheet, for the next searches too
  Future<void> saveWalkingSpeed(WalkingSpeed walkingSpeed) => _save(state.copyWith(walkingSpeed: walkingSpeed));
}

final journeyPreferencesProvider = NotifierProvider<JourneyPreferencesController, JourneyPreferences>(JourneyPreferencesController.new);
