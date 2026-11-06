import 'package:btox/providers/device_name.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('a device is called by its name and the app, or by the app alone', () {
    expect(deviceLabel(' Pixel 7 '), 'Pixel 7 (bTox)');
    expect(deviceLabel(''), 'bTox');
  });
}
