import 'dart:typed_data';

import 'package:btox/db/database.dart';
import 'package:btox/models/crypto.dart';
import 'package:btox/models/profile_settings.dart';
import 'package:btox/providers/device_name.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('a device is called by its name and the app, or by the app alone', () {
    expect(deviceLabel(' Pixel 7 '), 'Pixel 7 (bTox)');
    expect(deviceLabel(''), 'bTox');
  });

  test('links called by the app alone get the name of the device', () async {
    final db = Database(NativeDatabase.memory());
    addTearDown(db.close);
    final home = ToxAddress.of(
      PublicKey(Uint8List(32)..fillRange(0, 32, 1)),
      ToxAddressNospam(0),
    );
    Future<void> add(int key, String nickname, ToxAddress? linkedTo) =>
        db.addProfile(
          ProfilesCompanion.insert(
            settings: ProfileSettings(nickname: nickname, statusMessage: ''),
            secretKey: SecretKey(Uint8List(32)),
            publicKey: PublicKey(Uint8List(32)..fillRange(0, 32, key)),
            nospam: ToxAddressNospam(0),
            home: Value(linkedTo),
          ),
        );
    await add(2, 'bTox', home);
    await add(3, 'Tablet', home);
    await add(4, 'bTox', null);

    await nameLinks(db, 'Pixel 7');

    final names = [
      for (final p in await db.watchProfiles().first) p.settings.nickname,
    ];
    expect(names, ['Pixel 7 (bTox)', 'Tablet', 'bTox']);
  });
}
