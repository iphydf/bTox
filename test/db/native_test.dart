import 'dart:convert';
import 'dart:io';

import 'package:btox/db/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

class MockPathProvider extends Fake
    with MockPlatformInterfaceMixin
    implements PathProviderPlatform {
  final String _path;
  MockPathProvider(this._path);

  @override
  Future<String?> getApplicationSupportPath() async {
    return _path;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('btox_db_test');
    PathProviderPlatform.instance = MockPathProvider(tempDir.path);
  });

  tearDown(() {
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });

  test('constructDb creates an encrypted database file', () async {
    final db = await constructDb('test-key');
    // We need to trigger a database opening to see the file.
    await db.customSelect('SELECT 1').get();
    await db.close();

    final bytes = File('${tempDir.path}/bTox.sqlite').readAsBytesSync();
    expect(latin1.decode(bytes), isNot(startsWith('SQLite format 3')));
    expect(bytes, isNotEmpty);
  });
}
