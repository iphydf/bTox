// Run the shared conformance cases from test/sync/conformance/device.json
// against a linked profile to verify consistent behaviour across clients.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:btox/db/database.dart';
import 'package:btox/models/crypto.dart';
import 'package:btox/models/profile_settings.dart';
import 'package:btox/services/tox_sync.dart';
import 'package:btox/sync/event.dart';
import 'package:btox/sync/frames.dart';
import 'package:btox/sync/session_message.dart';
import 'package:convert/convert.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:toxcore/tox.dart' as toxcore show Connection;
import 'package:toxcore/tox.dart' hide Connection;
import 'package:toxcore/tox_events.dart';

import '../mocks/fake_notifier.dart';
import '../mocks/fake_toxcore.dart';

Future<void> _settle() => Future.delayed(const Duration(milliseconds: 50));

PublicKey _key(Object? hexKey) =>
    PublicKey(Uint8List.fromList(hex.decode(hexKey as String)));

/// Get the labels of the files that the device accepts without asking.
Future<List<String>> _accepts(
  Map<String, dynamic> file,
  Map<String, dynamic> c,
) async {
  final home = _key(file['keys']['me']);
  final db = Database(NativeDatabase.memory());
  final tox = FakeToxcore();
  final profileId = await db.addProfile(
    ProfilesCompanion.insert(
      signedIn: const Value(true),
      settings: ProfileSettings(nickname: 'Phone', statusMessage: ''),
      secretKey: SecretKey(Uint8List(32)),
      publicKey: _key(file['keys']['device']),
      nospam: ToxAddressNospam(0),
      home: Value(ToxAddress.of(home, ToxAddressNospam(0))),
    ),
  );
  await db.updateAppSettings(
    AppSettingsCompanion(autoAcceptFileSize: Value(file['auto_accept'] as int)),
  );
  final sync = ToxSync(
    db,
    tox,
    profileId,
    maxMessageLength: 100,
    notifier: fakeNotifier([]),
  );
  try {
    sync.start();
    await _settle();
    final number = FriendNumber(tox.friends.indexOf(home));
    sync.handleEvent(
      ToxEventFriendConnectionStatus(
        friendNumber: number,
        friendPublicKey: home.bytes,
        connectionStatus: toxcore.Connection.udp,
      ),
    );
    final events = [
      for (final e in c['events'] as List)
        (
          e['label'] as String,
          Uint8List.fromList(hex.decode(e['bytes'] as String)),
        ),
    ];
    for (final message in [
      const Hello(features: Features.accountSync),
      Events([for (final (_, bytes) in events) bytes]),
    ]) {
      for (final frame in frames(message.encode())) {
        sync.handleEvent(
          ToxEventFriendLosslessPacket(
            friendNumber: number,
            friendPublicKey: home.bytes,
            data: frame,
          ),
        );
      }
    }
    await _settle();
    await _settle();
    final reassembler = Reassembler();
    final accepted = {
      for (final (to, packet) in tox.losslessPackets)
        if (to == number.value)
          if (reassembler.push(packet) case final bytes?)
            if (SessionMessage.decode(bytes) case Events(events: final sent))
              for (final event in sent)
                if (SyncEvent.decode(event).content case FileAnswered(
                  :final file,
                  accepted: true,
                ))
                  file,
    };
    return [
      for (final (label, bytes) in events)
        if (accepted.contains(EventId.of(bytes))) label,
    ];
  } finally {
    sync.dispose();
    await db.close();
  }
}

void main() {
  final file =
      jsonDecode(File('test/sync/conformance/device.json').readAsStringSync())
          as Map<String, dynamic>;
  for (final c in (file['devices'] as List).cast<Map<String, dynamic>>()) {
    test(c['name'] as String, () async {
      expect(await _accepts(file, c), c['accepts']);
    });
  }
}
