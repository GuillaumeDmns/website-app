import 'package:device_info_plus/device_info_plus.dart';
import 'package:flutter/foundation.dart';

/// The system and its major version, as the backend counts it (`X-App-OS`): `android-16`, `ios-26`, `macos-15`,
/// `windows-11`, `linux`, `web-firefox`; null when unknown
Future<String?> loadOsTag([DeviceInfoPlugin? plugin]) async {
  final info = plugin ?? DeviceInfoPlugin();
  try {
    if (kIsWeb) {
      return 'web-${(await info.webBrowserInfo).browserName.name.toLowerCase()}';
    }
    return switch (defaultTargetPlatform) {
      TargetPlatform.android => osTag('android', (await info.androidInfo).version.release),
      TargetPlatform.iOS => osTag('ios', (await info.iosInfo).systemVersion),
      TargetPlatform.macOS => osTag('macos', '${(await info.macOsInfo).majorVersion}'),
      // Windows 11 still says 10: its builds start at 22000
      TargetPlatform.windows => await info.windowsInfo.then((windows) => osTag('windows', windows.buildNumber >= 22000 ? '11' : '${windows.majorVersion}')),
      TargetPlatform.linux => 'linux',
      TargetPlatform.fuchsia => 'fuchsia',
    };
  } catch (_) {
    return null;
  }
}

/// `android` and `16.0.1` → `android-16`; the system alone without a version
String osTag(String system, String version) {
  final major = RegExp(r'^\d{1,4}').firstMatch(version.trim())?.group(0);
  return major == null ? system : '$system-$major';
}

/// The kind of device from its screen (`X-App-Device`), never its model: `phone` under 600 logical pixels on the
/// shortest side, `tablet` above on Android and iOS, `desktop` on the desktop systems and a large browser window
String deviceKind({required TargetPlatform platform, required bool web, required double shortestSide}) {
  final desktopSystem = !web && (platform == TargetPlatform.linux || platform == TargetPlatform.macOS || platform == TargetPlatform.windows);
  if (desktopSystem) {
    return 'desktop';
  }
  if (shortestSide < 600) {
    return 'phone';
  }
  return web ? 'desktop' : 'tablet';
}
