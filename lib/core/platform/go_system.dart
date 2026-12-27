import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:geolocator/geolocator.dart';

import 'app_shown.dart';
import 'notification_access.dart';
import 'platforms.dart';

/// What the system holds back from GO, which the user can give it
enum GoSystemIssue {
  /// The position isn't allowed at all: the schedule leads ([GoSystemChecks.locationDenied])
  locationDenied,

  /// Only the approximate position is allowed (a few kilometers): GO can't follow the user, the schedule leads
  approximateLocation,

  /// No notification at all: nothing shows with the screen off, no alert rings
  notificationsOff,

  /// Notifications allowed, but not as a Live Update (Android 16: a setting per app): no chip, no lock screen progress
  liveUpdatesOff,
}

/// Asks the system what GO lacks, and opens the way to grant it. On Android; on iOS and macOS the position alone is
/// checked, elsewhere nothing.
class GoSystemChecks {
  const GoSystemChecks();

  static const _channel = MethodChannel('com.guillaumedamiens.live_notification/bridge');

  static bool get _android => !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  /// The position refused to the app. Apart from [issue], also asked for a departure followed, which needs no position
  Future<bool> locationDenied() async {
    if (!_android && !isApple) {
      return false;
    }
    try {
      final permission = await Geolocator.checkPermission();
      return permission == LocationPermission.denied || permission == LocationPermission.deniedForever;
    } catch (e) {
      debugPrint('Location permission unknown: $e');
      return false;
    }
  }

  /// The first thing to fix, the position before the notifications; null when nothing is missing or nothing is known
  Future<GoSystemIssue?> issue() async {
    if (!_android) {
      return null;
    }
    try {
      final permission = await Geolocator.checkPermission();
      final allowed = permission == LocationPermission.always || permission == LocationPermission.whileInUse;
      if (allowed && await Geolocator.getLocationAccuracy() == LocationAccuracyStatus.reduced) {
        return GoSystemIssue.approximateLocation;
      }
    } catch (e) {
      debugPrint('Location accuracy unknown: $e');
    }
    try {
      return switch (await _channel.invokeMethod<String>('notificationStatus')) {
        'off' => GoSystemIssue.notificationsOff,
        'liveOff' => GoSystemIssue.liveUpdatesOff,
        _ => null,
      };
    } catch (e) {
      debugPrint('Notification status unknown: $e');
      return null;
    }
  }

  /// The system's prompt or page where [issue] is fixed
  Future<void> fix(GoSystemIssue issue) async {
    try {
      switch (issue) {
        case GoSystemIssue.locationDenied:
          // The system's prompt while it still asks, else the app's settings
          if (await Geolocator.requestPermission() == LocationPermission.deniedForever) {
            await Geolocator.openAppSettings();
          }
        case GoSystemIssue.approximateLocation:
          // Android asks to change to the precise position; refused before, only its settings can
          await Geolocator.requestPermission();
          if (await Geolocator.getLocationAccuracy() == LocationAccuracyStatus.reduced) {
            await Geolocator.openAppSettings();
          }
        case GoSystemIssue.notificationsOff:
          // The system's prompt when it still asks, else the app's notification settings
          await const NotificationAccess().turnOn();
        case GoSystemIssue.liveUpdatesOff:
          await _channel.invokeMethod<void>('openNotificationSettings', {'live': true});
      }
    } catch (e) {
      debugPrint('GO system issue not fixed: $e');
    }
  }
}

/// Replaced in the tests
final goSystemChecksProvider = Provider<GoSystemChecks>((ref) => const GoSystemChecks());

/// What GO lacks now, asked again each time the app comes back on screen (from the system's settings), and each time
/// it is active again: the system's prompts (the notifications' permission, asked from its notice) only make it inactive
/// under them, and a permission granted there was said missing until the app was left
final goSystemIssueProvider = FutureProvider.autoDispose<GoSystemIssue?>((ref) {
  if (!ref.watch(appShownProvider)) {
    return null;
  }
  final lifecycle = AppLifecycleListener(onResume: ref.invalidateSelf);
  ref.onDispose(lifecycle.dispose);
  return ref.watch(goSystemChecksProvider).issue();
});

/// The position refused to the app, asked again like [goSystemIssueProvider]
final goLocationDeniedProvider = FutureProvider.autoDispose<bool>((ref) {
  if (!ref.watch(appShownProvider)) {
    return false;
  }
  final lifecycle = AppLifecycleListener(onResume: ref.invalidateSelf);
  ref.onDispose(lifecycle.dispose);
  return ref.watch(goSystemChecksProvider).locationDenied();
});
