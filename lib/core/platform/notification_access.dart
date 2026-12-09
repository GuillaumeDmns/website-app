import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// What the user answered to the system's prompt for the notifications
enum NotificationAnswer {
  granted,
  denied,

  /// The system no longer asks (refused twice): only the app's notification settings can turn them on
  blocked,
}

/// The notifications' permission (Android 13+ asks for it): asked at the end of the welcome pages, with what it is for
/// (audit N1), and when the user turns them on from GO or a departure followed; never as GO starts. Android only:
/// elsewhere nothing is asked (iOS's Live Activity needs no permission).
class NotificationAccess {
  const NotificationAccess();

  static const _channel = MethodChannel('com.guillaumedamiens.live_notification/bridge');

  static bool get _android => !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  /// Whether the app may post notifications; null when nothing is known (not Android)
  Future<bool?> enabled() async {
    if (!_android) {
      return null;
    }
    try {
      return await _channel.invokeMethod<String>('notificationStatus') != 'off';
    } catch (e) {
      debugPrint('Notification status unknown: $e');
      return null;
    }
  }

  /// The system's prompt, answered with what the user chose
  Future<NotificationAnswer> ask() async {
    try {
      return switch (await _channel.invokeMethod<String>('askNotifications')) {
        'granted' => NotificationAnswer.granted,
        'blocked' => NotificationAnswer.blocked,
        _ => NotificationAnswer.denied,
      };
    } catch (e) {
      debugPrint('Notifications not asked: $e');
      return NotificationAnswer.denied;
    }
  }

  /// The app's notification settings
  Future<void> openSettings() async {
    try {
      await _channel.invokeMethod<void>('openNotificationSettings', {'live': false});
    } catch (e) {
      debugPrint('Notification settings not opened: $e');
    }
  }

  /// The system's prompt, else the settings when it no longer asks; whether they are on afterwards
  Future<bool> turnOn() async {
    if (await ask() == NotificationAnswer.blocked) {
      await openSettings();
    }
    return await enabled() ?? false;
  }
}

/// Replaced in the tests
final notificationAccessProvider = Provider<NotificationAccess>((ref) => const NotificationAccess());
