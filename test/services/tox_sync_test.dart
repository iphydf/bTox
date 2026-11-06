import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:btox/db/database.dart';
import 'package:btox/messages/split_message.dart';
import 'package:btox/models/chat_view.dart';
import 'package:btox/models/crypto.dart';
import 'package:btox/models/id.dart';
import 'package:btox/models/persistence.dart';
import 'package:btox/models/profile_settings.dart';
import 'package:btox/providers/chats.dart';
import 'package:btox/services/chat_channel.dart';
import 'package:btox/services/message_notifier.dart';
import 'package:btox/services/tox_sync.dart';
import 'package:btox/sync/account.dart';
import 'package:btox/sync/event.dart';
import 'package:btox/sync/fact.dart';
import 'package:btox/sync/setting.dart';
import 'package:btox/sync/store.dart';
import 'package:convert/convert.dart' show hex;
import 'package:crypto/crypto.dart' show sha256;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:toxcore/tox.dart' as toxcore show Connection, UserStatus;
import 'package:toxcore/tox.dart' hide Connection, UserStatus;
import 'package:toxcore/tox_events.dart';

import '../mocks/fake_notifier.dart';
import '../mocks/fake_toxcore.dart';

final _friendAddress = ToxAddress.fromString('${'2' * 72}0000');
final _friend = _friendAddress.publicKey;
final _me = PublicKey(Uint8List(32));
final _account = GraphId.account(_me);
final _chat = GraphId.friend(_me, _friend);

Future<void> _until(bool Function() condition) async {
  for (int i = 0; i < 50 && !condition(); i++) {
    await Future.delayed(const Duration(milliseconds: 10));
  }
  expect(condition(), isTrue);
}

Future<void> _settle() => Future.delayed(const Duration(milliseconds: 50));

void main() {
  late Database db;
  late FakeToxcore tox;
  late Id<Profiles> profileId;
  late ToxSync sync;
  late List<Shown> shown;
  late List<String> requested;
  late List<PublicKey> unrequested;
  late MessageNotifier notifier;

  setUp(() async {
    db = Database(NativeDatabase.memory());
    addTearDown(db.close);
    tox = FakeToxcore();
    profileId = await db.addProfile(
      ProfilesCompanion.insert(
        signedIn: const Value(true),
        settings: ProfileSettings(nickname: 'Me', statusMessage: ''),
        secretKey: SecretKey(Uint8List(32)),
        publicKey: _me,
        nospam: ToxAddressNospam(0),
      ),
    );
    shown = [];
    requested = [];
    unrequested = [];
    notifier = fakeNotifier(
      shown,
      request: (_, from, message, _) async => requested.add(message),
      unrequested: unrequested,
    );
    sync = ToxSync(
      db,
      tox,
      profileId,
      maxMessageLength: 10,
      retryDelay: const Duration(milliseconds: 20),
      typingFor: const Duration(milliseconds: 50),
      notifier: notifier,
    );
    addTearDown(sync.dispose);
  });

  Future<void> want({bool withRequest = false, bool wanted = true}) =>
      db.addIntent(
        profileId,
        wanted
            ? WantFriend(
                pk: _friend,
                requestMessage: withRequest ? 'Add me' : null,
                nospam: withRequest ? _friendAddress.nospam : null,
              )
            : UnwantFriend(pk: _friend),
      );

  Future<List<EventContent>> contents(GraphId graph) async => [
    for (final (_, event) in rankOrder(
      await db.watchSyncEvents(profileId, graph).first,
    ))
      event.content,
  ];

  Future<AccountState> account() async => AccountState.of(
    rankOrder(await db.watchSyncEvents(profileId, _account).first),
  );

  void setOnline(FriendNumber friendNumber, bool online) => sync.handleEvent(
    ToxEventFriendConnectionStatus(
      friendNumber: friendNumber,
      friendPublicKey: tox.friendGetPublicKey(friendNumber).bytes,
      connectionStatus: online
          ? toxcore.Connection.udp
          : toxcore.Connection.none,
    ),
  );

  void receipt(int messageId) => sync.handleEvent(
    ToxEventFriendReadReceipt(
      friendNumber: FriendNumber(0),
      friendPublicKey: _friend.bytes,
      messageId: FriendMessageId(messageId),
    ),
  );

  Future<bool> delivered() async =>
      (await contents(_chat)).any((content) => content is Delivered);

  List<String> sentTexts() => [
    for (final (_, _, text) in tox.sentMessages) text,
  ];

  test('sets and records our name and status message', () async {
    sync.start();
    await _until(() => tox.name == 'Me');

    await db.updateProfileSettings(
      profileId,
      (s) => s.copyWith(nickname: 'New', statusMessage: 'Busy'),
    );
    await _until(() => tox.name == 'New' && tox.statusMessage == 'Busy');
    await _settle();
    final state = await account();
    expect((state.name, state.statusMessage), ('New', 'Busy'));
  });

  test('sends friend requests until accepted', () async {
    await want(withRequest: true);
    sync.start();
    await _until(() => tox.friends.isNotEmpty);
    expect(tox.friends, [_friend]);
    expect(tox.friendRequests, [(_friendAddress, 'Add me')]);

    setOnline(FriendNumber(0), true);
    await _settle();
    expect((await account()).friends[_friend]?.nospam, isNull);
  });

  test('asks a friend again who was added before', () async {
    await want();
    sync.start();
    await _until(() => tox.friends.isNotEmpty);

    // For example, a friend deletes us and we re-add them by address.
    await want(withRequest: true);
    await _until(() => tox.friendRequests.isNotEmpty);
    expect(tox.friendRequests, [(_friendAddress, 'Add me')]);
    expect(tox.deletedFriends, [0]);
  });

  test('deletes friends no longer wanted', () async {
    await want();
    sync.start();
    await _until(() => tox.friends.isNotEmpty);

    await want(wanted: false);
    await _until(() => tox.deletedFriends.isNotEmpty);
    expect(tox.deletedFriends, [0]);
    expect(await db.select(db.intents).get(), isEmpty);
  });

  test("tracks the friend's online state", () async {
    await want();
    sync.start();
    await _until(() => tox.friends.isNotEmpty);
    Future<FactValue?> connection() async =>
        (await db.watchLiveFacts(profileId).first)
            .of(Subject.friend(_friend))
            .whereType<ConnectionValue>()
            .singleOrNull;

    setOnline(FriendNumber(0), true);
    await _settle();
    expect(await connection(), const FactValue.connection(Connection.udp));

    setOnline(FriendNumber(0), false);
    await _settle();
    expect(await connection(), const FactValue.connection(Connection.none));
  });

  test("records a friend's status message and whether they're away", () async {
    await want();
    sync.start();
    await _until(() => tox.friends.isNotEmpty);

    sync.handleEvent(
      ToxEventFriendStatusMessage(
        friendNumber: FriendNumber(0),
        friendPublicKey: _friend.bytes,
        message: utf8.encode('Out for lunch'),
      ),
    );
    sync.handleEvent(
      ToxEventFriendStatus(
        friendNumber: FriendNumber(0),
        friendPublicKey: _friend.bytes,
        status: toxcore.UserStatus.away,
      ),
    );
    await _settle();
    expect(
      (await account()).facts.of(Subject.friend(_friend)),
      contains(const FactValue.statusMessage('Out for lunch')),
    );
    expect(
      (await db.watchLiveFacts(profileId).first).of(Subject.friend(_friend)),
      contains(const FactValue.status(UserStatus.away)),
    );
  });

  test('says Hello to friends coming online', () async {
    await want();
    sync.start();
    await _until(() => tox.friends.isNotEmpty);

    setOnline(FriendNumber(0), true);
    // Toxcore sends another online event when the friend switches from UDP to
    // TCP.
    sync.handleEvent(
      ToxEventFriendConnectionStatus(
        friendNumber: FriendNumber(0),
        friendPublicKey: _friend.bytes,
        connectionStatus: toxcore.Connection.tcp,
      ),
    );
    final (friendNumber, packet) = tox.losslessPackets.single;
    expect(friendNumber, 0);
    expect(packet, [0xb0, 0x03, 0x92, 0x00, 0x92, 0x01, 0x00]);
  });

  group('messages', () {
    setUp(() async {
      await want();
      sync.start();
      await _until(() => tox.friends.isNotEmpty);
    });

    test('are sent once the friend is online, until delivered', () async {
      await db.addSend(profileId, _chat, 'hi');
      await _settle();
      expect(tox.sentMessages, isEmpty);
      expect(await db.select(db.intents).get(), isEmpty);

      setOnline(FriendNumber(0), true);
      expect(sentTexts(), ['hi']);

      receipt(tox.sentMessages.single.$2);
      await _settle();
      expect(await contents(_chat), [
        isA<Send>(),
        isA<Sent>(),
        isA<Delivered>(),
      ]);

      setOnline(FriendNumber(0), false);
      setOnline(FriendNumber(0), true);
      await _settle();
      expect(sentTexts(), ['hi']);
    });

    test('are sent again after the friend went offline', () async {
      setOnline(FriendNumber(0), true);
      await db.addSend(profileId, _chat, 'hi');
      await _until(() => tox.sentMessages.isNotEmpty);

      setOnline(FriendNumber(0), false);
      setOnline(FriendNumber(0), true);
      expect(sentTexts(), ['hi', 'hi']);

      receipt(tox.sentMessages.first.$2);
      await _settle();
      expect(await delivered(), isFalse);
      expect((await contents(_chat)).whereType<Sent>(), hasLength(1));
    });

    test('that fail are sent again on the next attempt', () async {
      tox.unreachableFriends.add(0);
      setOnline(FriendNumber(0), true);
      await db.addSend(profileId, _chat, 'hi');
      await _settle();
      expect(tox.sentMessages, isEmpty);

      tox.unreachableFriends.clear();
      await _until(() => tox.sentMessages.isNotEmpty);
      expect(sentTexts(), ['hi']);
    });

    test('too long for Tox are delivered in parts', () async {
      setOnline(FriendNumber(0), true);
      await db.addSend(profileId, _chat, 'hello brave new world');
      await _until(() => tox.sentMessages.isNotEmpty);
      expect(sentTexts(), ['hello ', 'brave new ', 'world']);

      for (final (_, messageId, _) in tox.sentMessages.take(2)) {
        receipt(messageId);
      }
      await _settle();
      expect(await delivered(), isFalse);

      receipt(tox.sentMessages.last.$2);
      await _settle();
      expect(await delivered(), isTrue);
    });

    test('in parts go on after a restart from what arrived', () async {
      setOnline(FriendNumber(0), true);
      await db.addSend(profileId, _chat, 'hello brave new world');
      await _until(() => tox.sentMessages.isNotEmpty);
      for (final (_, messageId, _) in tox.sentMessages.take(2)) {
        receipt(messageId);
      }
      await _settle();
      sync.dispose();

      final again = FakeToxcore();
      final restarted = ToxSync(
        db,
        again,
        profileId,
        maxMessageLength: 10,
        retryDelay: const Duration(milliseconds: 20),
      );
      addTearDown(restarted.dispose);
      restarted.start();
      await _until(() => again.friends.isNotEmpty);
      restarted.handleEvent(
        ToxEventFriendConnectionStatus(
          friendNumber: FriendNumber(0),
          friendPublicKey: _friend.bytes,
          connectionStatus: toxcore.Connection.udp,
        ),
      );
      await _until(() => again.sentMessages.isNotEmpty);
      expect([for (final (_, _, text) in again.sentMessages) text], ['world']);
    });

    test('in parts go on where Tox stopped, once it takes more', () async {
      tox.sendQueueRoom = 1;
      setOnline(FriendNumber(0), true);
      await db.addSend(profileId, _chat, 'hello brave new world');
      await _until(() => tox.sentMessages.isNotEmpty);
      await _settle();
      expect(sentTexts(), ['hello ']);
      expect((await contents(_chat)).whereType<Sent>(), isEmpty);

      tox.sendQueueRoom = null;
      await _until(() => tox.sentMessages.length == 3);
      expect(sentTexts(), ['hello ', 'brave new ', 'world']);
      await _settle();
      expect((await contents(_chat)).whereType<Sent>(), hasLength(1));
    });
  });

  group('typing', () {
    setUp(() async {
      await want();
      sync.start();
      await _until(() => tox.friends.isNotEmpty);
      setOnline(FriendNumber(0), true);
    });

    Future<bool> friendTyping() async =>
        isTyping(await db.watchLiveFacts(profileId).first, _friend);

    test('shows a friend typing until they go offline', () async {
      sync.handleEvent(
        ToxEventFriendTyping(
          friendNumber: FriendNumber(0),
          friendPublicKey: _friend.bytes,
          typing: true,
        ),
      );
      await _settle();
      expect(await friendTyping(), isTrue);

      setOnline(FriendNumber(0), false);
      await _settle();
      expect(await friendTyping(), isFalse);
    });

    test('tells a friend we type, and that we stopped after a while', () async {
      TypingNotice(ChatRef(profileId, _chat)).typing(typing: true);
      await _until(() => tox.typingTold.length == 2);
      expect(tox.typingTold, [(0, true), (0, false)]);
    });

    test('shows and tells nothing with typing turned off', () async {
      await db.updateProfileSettings(
        profileId,
        (s) => s.copyWith(typingIndicators: false),
      );
      await _settle();
      sync.handleEvent(
        ToxEventFriendTyping(
          friendNumber: FriendNumber(0),
          friendPublicKey: _friend.bytes,
          typing: true,
        ),
      );
      TypingNotice(ChatRef(profileId, _chat)).typing(typing: true);
      await _settle();
      expect(await friendTyping(), isFalse);
      expect(tox.typingTold, isEmpty);
    });
  });

  test('splitMessage never splits a character', () {
    List<String> split(String text, int maxBytes) => [
      for (final part in splitMessage(utf8.encode(text), maxBytes))
        utf8.decode(part),
    ];
    expect(split('ü' * 6 + '😀' * 3, 7), ['üüü', 'üüü', '😀', '😀', '😀']);
    expect(split('a bbbbbbbbbbb', 10), ['a bbbbbbbb', 'bbb']);
  });

  void receive(FriendNumber friendNumber, List<int> message) =>
      sync.handleEvent(
        ToxEventFriendMessage(
          friendNumber: friendNumber,
          friendPublicKey: tox.friendGetPublicKey(friendNumber).bytes,
          type: MessageType.normal,
          message: Uint8List.fromList(message),
        ),
      );

  test('keeps its account log as it is when we read a chat', () async {
    await want();
    sync.start();
    await _until(() => tox.friends.isNotEmpty);
    receive(FriendNumber(0), utf8.encode('hi'));
    await _settle();
    final before = await contents(_account);
    final (hi, received) =
        (await db.watchSyncEvents(profileId, _chat).first).single;
    await db.setRead(profileId, _chat, (received.rank, hi));
    await _settle();
    expect(await contents(_account), before);
  });

  test('deletes a friend with their chat, which starts over', () async {
    await want();
    sync.start();
    await _until(() => tox.friends.isNotEmpty);
    receive(FriendNumber(0), utf8.encode('hi'));
    await _settle();
    final (hi, received) =
        (await db.watchSyncEvents(profileId, _chat).first).single;
    await db.setRead(profileId, _chat, (received.rank, hi));
    final file = File('${Directory.systemTemp.createTempSync().path}/cat.png')
      ..writeAsStringSync('meow');
    await db.addTransfer(
      TransfersCompanion.insert(
        profileId: profileId,
        graph: _chat,
        incoming: true,
        name: 'cat.png',
        size: 4,
        path: file.path,
        state: FileState.done,
      ),
    );
    await _settle();

    await db.addIntent(profileId, UnwantFriend(pk: _friend), deleteChat: true);
    await _until(() => tox.deletedFriends.isNotEmpty);
    await _settle();
    expect(await contents(_chat), isEmpty);
    expect(await db.select(db.transfers).get(), isEmpty);
    expect(file.existsSync(), isFalse);

    // Older versions wrote read markers that point into the deleted chat, so new
    // messages come after.
    await want();
    await _until(() => tox.friends.length == 2);
    receive(FriendNumber(1), utf8.encode('hi again'));
    await _settle();
    final (_, again) =
        (await db.watchSyncEvents(profileId, _chat).first).single;
    expect(again.rank, greaterThan(received.rank));
  });

  test('records and notifies messages, except for the open chat', () async {
    await want();
    sync.start();
    await _until(() => tox.friends.isNotEmpty && tox.name == 'Me');

    notifier.openChat = ChatRef(profileId, _chat);
    receive(FriendNumber(0), utf8.encode('seen'));
    await _settle();
    notifier.openChat = null;
    receive(FriendNumber(0), utf8.encode('Grüße ✓'));
    await _settle();

    expect(
      [
        for (final content in await contents(_chat))
          utf8.decode((content as Received).message),
      ],
      ['seen', 'Grüße ✓'],
    );
    expect(shown, [(ChatRef(profileId, _chat), null, 'Grüße ✓', 'Me')]);

    // When muted, even mentions do not notify until we unmute.
    shown.clear();
    final scope = Scope.conversation(_chat);
    await db.addIntent(
      profileId,
      SettingContent(
        scope: scope,
        setting: Kept(
          Setting.mute(
            until: DateTime.now().add(const Duration(hours: 1)),
            mentions: false,
          ),
        ),
      ),
    );
    await _settle();
    expect((await account()).setting<Mute>(scope), isNotNull);
    receive(FriendNumber(0), utf8.encode('Me: quiet'));
    await _settle();
    await db.addIntent(
      profileId,
      ClearSetting(scope: scope, kind: Setting.muteKind),
    );
    await _settle();
    receive(FriendNumber(0), utf8.encode('loud'));
    await _settle();
    expect(shown, [(ChatRef(profileId, _chat), null, 'loud', 'Me')]);
  });

  test('keeps the bytes, and notifies a zero byte as \\0', () async {
    await want();
    sync.start();
    await _until(() => tox.friends.isNotEmpty);

    final hi = Uint8List.fromList([
      ...utf8.encode('hi'),
      0,
      ...utf8.encode('1'),
    ]);
    receive(FriendNumber(0), hi);
    receive(FriendNumber(0), utf8.encode('plain'));
    await _settle();

    expect(
      [
        for (final content in await contents(_chat))
          (content as Received).message,
      ],
      [hi, utf8.encode('plain')],
    );
    expect(
      [for (final s in shown) s.$3],
      [
        r'hi\0'
            '1',
        'plain',
      ],
    );
  });

  test('ignores messages from unknown friends', () async {
    await want();
    sync.start();
    await _until(() => tox.friends.isNotEmpty);

    receive(FriendNumber(1), utf8.encode('from a stranger'));
    receive(FriendNumber(0), utf8.encode('from a friend'));
    await _settle();

    expect(await contents(_chat), hasLength(1));
  });

  test('records friend names', () async {
    await want();
    sync.start();
    await _until(() => tox.friends.isNotEmpty);

    sync.handleEvent(
      ToxEventFriendName(
        friendNumber: FriendNumber(0),
        friendPublicKey: _friend.bytes,
        name: utf8.encode('Home'),
      ),
    );
    await _settle();
    expect((await account()).friends[_friend]?.name, 'Home');
  });

  test('keeps the latest friend request, telling of each', () async {
    sync.start();
    await _settle();
    for (final message in ['add me', 'please add me', 'please add me']) {
      sync.handleEvent(
        ToxEventFriendRequest(
          publicKey: _friend,
          message: utf8.encode(message),
        ),
      );
    }
    await _settle();

    final friend = (await account()).friends[_friend]!;
    expect((friend.request, friend.wanted), ('please add me', false));
    expect(requested, ['add me', 'please add me']);
    expect(
      (await contents(_account)).whereType<FriendRequested>(),
      hasLength(2),
    );
    expect(tox.friends, isEmpty);

    // A declined friend request stays declined when the sender resends it.
    await want(wanted: false);
    await _settle();
    expect(unrequested, [_friend]);
    requested.clear();
    for (final message in ['please add me', 'it is me, Bob']) {
      sync.handleEvent(
        ToxEventFriendRequest(
          publicKey: _friend,
          message: utf8.encode(message),
        ),
      );
      await _settle();
    }
    expect((await account()).friends[_friend]?.request, 'it is me, Bob');
    expect(requested, ['it is me, Bob']);
  });

  test('announces files and cancels declined files', () async {
    await want();
    sync.start();
    await _until(() => tox.friends.isNotEmpty);
    await db.updateAppSettings(
      const AppSettingsCompanion(autoAcceptFileSize: Value(0)),
    );
    await _settle();

    void offer(FileNumber fileNumber, FileKind kind) => sync.handleEvent(
      ToxEventFileRecv(
        friendNumber: FriendNumber(0),
        friendPublicKey: _friend.bytes,
        fileNumber: fileNumber,
        fileSerial: 0,
        kind: FileKind(kind.value),
        fileSize: 10,
        filename: utf8.encode('a.txt'),
      ),
    );
    offer(FileNumber(0), FileKind.sticker);
    offer(FileNumber(1), FileKind.data);
    final offered = await db
        .watchTransfers(profileId)
        .firstWhere((transfers) => transfers.isNotEmpty);
    expect(offered.single.state, FileState.offered);
    expect(shown, [(ChatRef(profileId, _chat), null, '📎 a.txt', 'Me')]);
    expect((await db.watchReceivedRanks(profileId).first)[_chat], hasLength(1));
    expect(tox.fileControls, [(0, 0, FileControl.cancel)]);

    await db.setTransferState(offered.single.id, FileState.cancelled);
    await _until(() => tox.fileControls.length == 2);
    expect(tox.fileControls.last, (0, 1, FileControl.cancel));
    await _settle();
    expect(await contents(_chat), [
      isA<FileStarted>(),
      isA<FileEnded>().having((e) => e.ok, 'ok', false),
    ]);
  });

  test("keeps a friend's avatar until they send an empty one", () async {
    await want();
    sync.start();
    await _until(() => tox.friends.isNotEmpty);
    final bytes = Uint8List.fromList([1, 2, 3]);
    final blob = BlobId(Uint8List.fromList(sha256.convert(bytes).bytes));
    tox.fileIds[(0, 0)] = blob.bytes;
    void offer(FileNumber fileNumber, int size) => sync.handleEvent(
      ToxEventFileRecv(
        friendNumber: FriendNumber(0),
        friendPublicKey: _friend.bytes,
        fileNumber: fileNumber,
        fileSerial: 0,
        kind: FileKind.avatar,
        fileSize: size,
        filename: Uint8List(0),
      ),
    );
    BlobId? avatar(AccountState state) => state.facts
        .of(Subject.friend(_friend))
        .whereType<AvatarValue>()
        .firstOrNull
        ?.blob;

    offer(FileNumber(0), bytes.length);
    await _until(() => tox.fileControls.isNotEmpty);
    expect(tox.fileControls.single, (0, 0, FileControl.resume));
    for (final data in [bytes, Uint8List(0)]) {
      sync.handleEvent(
        ToxEventFileRecvChunk(
          friendNumber: FriendNumber(0),
          friendPublicKey: _friend.bytes,
          fileNumber: FileNumber(0),
          fileSerial: 0,
          position: 0,
          data: data,
        ),
      );
    }
    await _settle();
    expect(await db.getAvatar(profileId, blob), bytes);
    expect(avatar(await account()), blob);

    offer(FileNumber(1), 0);
    await _settle();
    expect(avatar(await account()), isNull);
    expect(await db.getAvatar(profileId, blob), isNull);
    expect(tox.fileControls.last, (0, 1, FileControl.cancel));
  });

  test('keeps no avatar but the one offered', () async {
    await want();
    sync.start();
    await _until(() => tox.friends.isNotEmpty);
    final bytes = Uint8List.fromList([1, 2, 3]);
    final blob = BlobId(Uint8List.fromList(sha256.convert(bytes).bytes));
    void offer(FileNumber fileNumber) {
      tox.fileIds[(0, fileNumber.value)] = blob.bytes;
      sync.handleEvent(
        ToxEventFileRecv(
          friendNumber: FriendNumber(0),
          friendPublicKey: _friend.bytes,
          fileNumber: fileNumber,
          fileSerial: 0,
          kind: FileKind.avatar,
          fileSize: bytes.length,
          filename: Uint8List(0),
        ),
      );
    }

    void chunk(FileNumber fileNumber, int position, List<int> data) =>
        sync.handleEvent(
          ToxEventFileRecvChunk(
            friendNumber: FriendNumber(0),
            friendPublicKey: _friend.bytes,
            fileNumber: fileNumber,
            fileSerial: 0,
            position: position,
            data: Uint8List.fromList(data),
          ),
        );

    offer(FileNumber(0));
    await _until(() => tox.fileControls.length == 1);
    chunk(FileNumber(0), 0, [3, 2, 1]);
    chunk(FileNumber(0), 3, []);
    offer(FileNumber(1));
    await _until(() => tox.fileControls.length == 2);
    chunk(FileNumber(1), 1, bytes);
    await _settle();
    expect(tox.fileControls.last, (0, 1, FileControl.cancel));
    expect(await db.getAvatar(profileId, blob), isNull);
  });

  test("sends friends coming online the account's avatar", () async {
    final bytes = Uint8List.fromList([1, 2, 3]);
    final blob = BlobId(Uint8List.fromList(sha256.convert(bytes).bytes));
    await db.setAvatar(profileId, blob, bytes);
    await db.updateProfileSettings(profileId, (s) => s.copyWith(avatar: blob));
    await want();
    sync.start();
    await _until(() => tox.friends.isNotEmpty);
    setOnline(FriendNumber(0), true);
    await _until(() => tox.fileSends.isNotEmpty);
    expect(tox.fileSends.single, (
      0,
      bytes.length,
      '${hex.encode(blob.bytes)}.png',
    ));
    final (kind, fileId) = tox.fileSendKinds.single;
    expect(kind, FileKind.avatar);
    expect(fileId?.bytes, blob.bytes);
    sync.handleEvent(
      ToxEventFileChunkRequest(
        friendNumber: FriendNumber(0),
        friendPublicKey: _friend.bytes,
        fileNumber: FileNumber(0),
        fileSerial: 0,
        position: 0,
        length: bytes.length,
      ),
    );
    expect(tox.fileChunks.single.$4, bytes);

    sync.handleEvent(
      ToxEventFileRecvControl(
        friendNumber: FriendNumber(0),
        friendPublicKey: _friend.bytes,
        fileNumber: FileNumber(0),
        fileSerial: 0,
        control: FileControl.cancel,
      ),
    );
    sync.handleEvent(
      ToxEventFileChunkRequest(
        friendNumber: FriendNumber(0),
        friendPublicKey: _friend.bytes,
        fileNumber: FileNumber(0),
        fileSerial: 0,
        position: 0,
        length: bytes.length,
      ),
    );
    expect(tox.fileChunks, hasLength(1));
  });

  test('ends the calls that were going on when it stopped', () async {
    final call = SyncEvent(
      graph: _chat,
      author: _me,
      parents: const [],
      rank: 0,
      time: 0,
      content: const Call(sender: 'Me', incoming: false, video: false),
    );
    final bytes = call.encode();
    await db.addSyncEvents(profileId, [(EventId.of(bytes), call, bytes)]);
    sync.start();
    await _settle();
    expect(await contents(_chat), [
      call.content,
      CallEnded(call: EventId.of(bytes)),
    ]);
  });
}
