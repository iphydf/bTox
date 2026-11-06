import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:toxcore/ffi/generated/toxcore.ffi.dart';
import 'package:toxcore/messagepack.dart';
import 'package:toxcore/tox.dart';
import 'package:toxcore/tox_events.dart';

void main() {
  test('an event that can\'t be read is left out of its batch', () {
    final packer = Packer()..packListLength(3);
    // A conference type newer than these bindings.
    packer
      ..packListLength(2)
      ..packInt(Tox_Event_Type.TOX_EVENT_TYPE_CONFERENCE_INVITE.value)
      ..packListLength(4)
      ..packInt(0)
      ..packBinary(List.filled(32, 1))
      ..packInt(7)
      ..packBinary([1, 2, 3]);
    // An event type newer than these bindings.
    packer
      ..packListLength(2)
      ..packInt(200)
      ..packInt(0);
    packer
      ..packListLength(2)
      ..packInt(Tox_Event_Type.TOX_EVENT_TYPE_FRIEND_TYPING.value)
      ..packListLength(3)
      ..packInt(0)
      ..packBinary(List.filled(32, 1))
      ..packBool(true);

    expect(unpackEvents(Unpacker(packer.takeBytes())), [
      Event.friendTyping(
        friendNumber: const FriendNumber(0),
        friendPublicKey: Uint8List.fromList(List.filled(32, 1)),
        typing: true,
      ),
    ]);
  });
}
