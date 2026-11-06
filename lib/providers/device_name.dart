import 'package:btox/logger.dart';
import 'package:btox/providers/host_name.dart';
import 'package:device_info_plus/device_info_plus.dart';
import 'package:riverpod/riverpod.dart';

const _logger = Logger(['DeviceName']);

const _app = 'bTox';

/// The name the user gave this device: the device name setting on phones,
/// the computer's name on desktops, and the browser on the web. Empty where
/// the platform gives none.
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

/// This device's name for the home device and the other devices of a linked
/// account. It has the name of the device and the app, as more than one app
/// can link from a device.
String deviceLabel(String name) =>
    name.trim().isEmpty ? _app : '${name.trim()} ($_app)';
