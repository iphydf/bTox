import 'package:btox/db/database.dart';
import 'package:btox/logger.dart';
import 'package:btox/providers/host_name.dart';
import 'package:device_info_plus/device_info_plus.dart';
import 'package:riverpod/riverpod.dart';

const _logger = Logger(['DeviceName']);

const _app = 'bTox';

/// Read the platform device name (device setting on mobile, hostname on
/// desktop, browser on web, or empty if unavailable).
final deviceNameProvider = FutureProvider<String>((ref) async {
  try {
    return switch (await DeviceInfoPlugin().deviceInfo) {
      AndroidDeviceInfo(:final name, :final model) =>
        name.isEmpty ? model : name,
      IosDeviceInfo(:final name) => name,
      MacOsDeviceInfo(:final computerName) => computerName,
      WindowsDeviceInfo(:final computerName) => computerName,
      WebBrowserInfo(:final browserName) => switch (browserName) {
        BrowserName.unknown => '',
        BrowserName(:final name) =>
          '${name[0].toUpperCase()}${name.substring(1)}',
      },
      _ => hostName(),
    };
  } catch (e) {
    _logger.w('No device name: $e');
    return '';
  }
});

/// Read the name of the operating system, like "Android 16", or empty if
/// unavailable.
final systemNameProvider = FutureProvider<String>((ref) async {
  try {
    return switch (await DeviceInfoPlugin().deviceInfo) {
      AndroidDeviceInfo(:final version) => 'Android ${version.release}',
      IosDeviceInfo(:final systemName, :final systemVersion) =>
        '$systemName $systemVersion',
      MacOsDeviceInfo(:final osRelease) => 'macOS $osRelease',
      WindowsDeviceInfo(:final productName) => productName,
      LinuxDeviceInfo(:final prettyName) => prettyName,
      _ => '',
    };
  } catch (e) {
    _logger.w('No system name: $e');
    return '';
  }
});

/// Format this device's label for linked accounts. This includes both the
/// device name and app name, because multiple apps can link from the same
/// machine.
String deviceLabel(String name) =>
    name.trim().isEmpty ? _app : '${name.trim()} ($_app)';

/// Rename the linked profiles still called "bTox" after this device.
/// Versions before device names called every link that.
Future<void> nameLinks(Database db, String name) async {
  final label = deviceLabel(name);
  if (label == _app) {
    return;
  }
  for (final profile in await db.watchProfiles().first) {
    if (profile.home != null && profile.settings.nickname == _app) {
      await db.updateProfileSettings(
        profile.id,
        (s) => s.copyWith(nickname: label),
      );
    }
  }
}
