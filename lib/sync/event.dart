import 'dart:typed_data';

import 'package:btox/models/crypto.dart';
import 'package:btox/sync/codec.dart';
import 'package:btox/sync/fact.dart';
import 'package:btox/sync/setting.dart';
import 'package:drift/drift.dart' show TypeConverter;
import 'package:freezed_annotation/freezed_annotation.dart';
import 'package:toxcore/tox.dart';

part 'event.freezed.dart';

/// An event paired with its ID and raw encoded bytes (which determine the ID).
typedef NewEvent = (EventId, SyncEvent, Uint8List);

const eventVersion = 3;

// Conversation kinds are numbered from 0 and account kinds from 64.
const _tagReceived = 0;
const _tagSend = 1;
const _tagSent = 2;
const _tagDelivered = 3;
const _tagNotice = 4;
const _tagFileStarted = 5;
const _tagFileEnded = 6;
const _tagFileAnswered = 7;
const _tagCall = 8;
const _tagCallEnded = 9;
const _tagReceivedPrivately = 10;
const _tagSendPrivately = 11;
const _tagPeerJoined = 12;
const _tagPeerLeft = 13;
const _tagPeerRenamed = 14;
const _tagTopicSet = 15;
const _tagTitleSet = 16;
const _tagModerated = 17;
const _tagRefused = 18;
const _tagWantFriend = 64;
const _tagUnwantFriend = 65;
const _tagReadUpTo = 66;
const _tagFriendRequested = 67;
const _tagMergeChat = 68;
const _tagRelayBot = 69;
const _tagFact = 70;
const _tagWant = 71;
const _tagChatInvite = 72;
const _tagAnswerInvite = 73;
const _tagInviteJoined = 74;
const _tagSetting = 75;
const _tagClearSetting = 76;
const _tagDevice = 77;
const _tagDeviceGone = 78;
const _tagNewChat = 79;
const _tagJoinChat = 80;
const _tagInviteToChat = 81;
const _tagChatJoined = 82;
const _tagPushEndpoint = 83;
const _tagDeviceInfo = 84;

const _kindNormal = 0;
const _kindAction = 1;

const _chatGroup = 0;
const _chatConference = 1;

/// The kind of chat a [ChatId] identifies.
enum ChatKind { group, conference }

@freezed
sealed class ChatId with _$ChatId {
  const factory ChatId.group(GroupChatId id) = GroupChat;
  const factory ChatId.conference(ConferenceId id) = ConferenceChat;

  const ChatId._();

  /// The graph ID for this conversation.
  GraphId get graph => switch (this) {
    GroupChat(:final id) => GraphId.group(id),
    ConferenceChat(:final id) => GraphId.conference(id),
  };
}

/// An account that a client holds: [account] is the key of its home, and
/// [home] is true if the client is that home.
@freezed
abstract class HeldAccount with _$HeldAccount {
  const factory HeldAccount({
    required PublicKey account,
    required String name,
    required bool home,
  }) = _HeldAccount;
}

@freezed
sealed class EventContent with _$EventContent {
  const factory EventContent.wantFriend({
    required PublicKey pk,
    String? requestMessage,
    // Combined with [pk] to form the friend request address.
    ToxAddressNospam? nospam,
  }) = WantFriend;
  const factory EventContent.unwantFriend({required PublicKey pk}) =
      UnwantFriend;
  // Records that messages in [graph] up to [event] (rank [rank]) were read.
  const factory EventContent.readUpTo({
    required GraphId graph,
    required EventId event,
    required int rank,
  }) = ReadUpTo;
  const factory EventContent.friendRequested({
    required PublicKey pk,
    required String message,
  }) = FriendRequested;
  // [chat] shows with [into], as [bot] in [chat] and [intoBot] in [into]
  // relay messages between them, or unmerged where [merged] is false.
  const factory EventContent.mergeChat({
    required ChatId chat,
    required PublicKey bot,
    required ChatId into,
    required PublicKey intoBot,
    required bool merged,
  }) = MergeChat;
  // Mark [bot] in [chat] as relaying messages from another chat as
  // `<name> text` (or stop marking it when [relays] is false).
  const factory EventContent.relayBot({
    required ChatId chat,
    required PublicKey bot,
    required bool relays,
  }) = RelayBot;
  // A fact reported by Tox for [subject].
  const factory EventContent.fact({
    required Subject subject,
    required FactValue value,
  }) = FactContent;
  // A fact a device wants Tox to set for [subject].
  const factory EventContent.want({
    required Subject subject,
    required FactValue value,
  }) = Wish;
  // Friend [from] invites the account to a chat named [name] (empty for
  // conferences). [invite] is the data Tox uses to join.
  const factory EventContent.chatInvite({
    required PublicKey from,
    required ChatKind kind,
    required String name,
    required Uint8List invite,
  }) = ChatInvite;
  // Response from a device to [invite]: join the chat (with [password] if
  // required by the group) or decline.
  const factory EventContent.answerInvite({
    required EventId invite,
    required bool join,
    String? password,
  }) = AnswerInvite;
  // Result of the home device joining [invite]. The chat ID is null if Tox
  // refused. [needsPassword] is true if the password was missing or wrong.
  const factory EventContent.inviteJoined({
    required EventId invite,
    ChatId? chat,
    @Default(false) bool needsPassword,
  }) = InviteJoined;
  // We store raw message bytes as received from Tox and only decode them for
  // display.
  const factory EventContent.received({
    PublicKey? from,
    required String sender,
    required Uint8List message,
    required MessageType kind,
  }) = Received;
  const factory EventContent.send({
    required String sender,
    required Uint8List message,
    required MessageType kind,
  }) = Send;
  // A private message from [from] to the account in a group.
  const factory EventContent.receivedPrivately({
    required PublicKey from,
    required String sender,
    required Uint8List message,
    required MessageType kind,
  }) = ReceivedPrivately;
  // Ask the home device to send a private message to [to] in a group (handled
  // the same way as [EventContent.send]).
  const factory EventContent.sendPrivately({
    required PublicKey to,
    required String sender,
    required Uint8List message,
    required MessageType kind,
  }) = SendPrivately;
  // Chat notice events formatted by clients (recording [by] when known, [name],
  // and the target peer).
  const factory EventContent.peerJoined({
    required PublicKey peer,
    required String name,
  }) = PeerJoined;
  // [name] is what they were last called.
  const factory EventContent.peerLeft({
    required PublicKey peer,
    required String name,
  }) = PeerLeft;
  const factory EventContent.peerRenamed({
    required PublicKey peer,
    required String old,
    required String name,
  }) = PeerRenamed;
  // Group topic change.
  const factory EventContent.topicSet({
    PublicKey? by,
    required String name,
    required String topic,
  }) = TopicSet;
  // Chat title change (conference title or group name).
  const factory EventContent.titleSet({
    PublicKey? by,
    required String name,
    required String title,
  }) = TitleSet;
  // [peer] got [role], or was kicked where it's null.
  const factory EventContent.moderated({
    PublicKey? by,
    required String name,
    PublicKey? peer,
    required String peerName,
    Role? role,
  }) = Moderated;
  // The home took [event] from a device but can't carry it out. The [reason]
  // says why.
  const factory EventContent.refused({
    required EventId event,
    required String reason,
  }) = Refused;
  const factory EventContent.sent({required EventId intent}) = Sent;
  const factory EventContent.delivered({required EventId intent}) = Delivered;
  const factory EventContent.notice({required String text}) = Notice;
  const factory EventContent.fileStarted({
    required String sender,
    FileId? fileId,
    required String name,
    required int size,
    required bool incoming,
    // The blob ID a linked device wants the home device to send.
    BlobId? blob,
  }) = FileStarted;
  const factory EventContent.fileEnded({
    required EventId file,
    required bool ok,
    // The blob ID stored on the home device when the transfer succeeded.
    BlobId? blob,
  }) = FileEnded;
  // Response from a device to a file offer received by the home device.
  const factory EventContent.fileAnswered({
    required EventId file,
    required bool accepted,
  }) = FileAnswered;
  // Recorded when a call begins ringing.
  const factory EventContent.call({
    required String sender,
    required bool incoming,
    required bool video,
  }) = Call;
  // [declined] is true if we declined a ringing call instead of missing it.
  const factory EventContent.callEnded({
    required EventId call,
    Duration? duration,
    @Default(false) bool declined,
  }) = CallEnded;
  // Sets [setting] for [scope]. Per scope and kind, the last writer wins.
  const factory EventContent.setting({
    required Scope scope,
    required Kept<Setting> setting,
  }) = SettingContent;
  // Back to the default: no setting of [kind] for [scope].
  const factory EventContent.clearSetting({
    required Scope scope,
    required int kind,
  }) = ClearSetting;

  // Register a device on this account with a public key and display name.
  const factory EventContent.device({
    required PublicKey pk,
    required String name,
  }) = DeviceContent;
  const factory EventContent.deviceGone({required PublicKey pk}) = DeviceGone;
  // Ask the home device to create a new chat.
  const factory EventContent.newChat({
    required ChatKind kind,
    required String name,
    required Privacy privacy,
  }) = NewChat;
  // Ask the home device to join a public group by chat ID.
  const factory EventContent.joinChat({
    required GroupChatId chatId,
    String? password,
  }) = JoinChat;
  // Asks the home to invite [friend] to [chat].
  const factory EventContent.inviteToChat({
    required ChatId chat,
    required PublicKey friend,
  }) = InviteToChat;
  // The home's answer to the [NewChat] or [JoinChat] event [intent]: the chat,
  // or none if Tox refused.
  const factory EventContent.chatJoined({
    required EventId intent,
    ChatId? chat,
  }) = ChatJoined;
  // The Web Push [url] at which the home wakes [device], with the P-256 [key]
  // and [auth] secret to encrypt for, and whether to include a [preview]. An
  // empty [url] takes it back.
  const factory EventContent.pushEndpoint({
    required PublicKey device,
    required String url,
    required Uint8List key,
    required Uint8List auth,
    @Default(false) bool preview,
  }) = PushEndpointContent;
  // Describes [device]: the client [app], the [host] (device name of a phone,
  // host name of a computer), the [os] and the [accounts] the client holds.
  const factory EventContent.deviceInfo({
    required PublicKey device,
    required String app,
    required String host,
    required String os,
    required List<HeldAccount> accounts,
  }) = DeviceInfoContent;

  /// From a newer version: stored and passed on, but not understood.
  const factory EventContent.unknown(int tag) = UnknownContent;
}

int _kindValue(MessageType kind) => switch (kind) {
  MessageType.action => _kindAction,
  _ => _kindNormal,
};

MessageType _kindOf(int value) => switch (value) {
  _kindAction => MessageType.action,
  _ => MessageType.normal,
};

int _chatKindValue(ChatKind kind) => switch (kind) {
  ChatKind.group => _chatGroup,
  ChatKind.conference => _chatConference,
};

ChatKind? _chatKindOf(int value) => switch (value) {
  _chatGroup => ChatKind.group,
  _chatConference => ChatKind.conference,
  _ => null,
};

ArrayWriter encodeChat(ChatId chat) => switch (chat) {
  GroupChat(:final id) => ArrayWriter().uint(_chatGroup).bin(id.bytes),
  ConferenceChat(:final id) =>
    ArrayWriter().uint(_chatConference).bin(id.bytes),
};

BlobId? _blob(Fields f) => switch (f.optBin()) {
  final blob? => BlobId(blob),
  null => null,
};

PublicKey? _key(Fields f) => switch (f.optBin()) {
  final key? => PublicKey(key),
  null => null,
};

ChatId decodeChat(Fields f) => f.variant<ChatId>(
  (kind, chat) => switch (kind) {
    _chatGroup => GroupChat(GroupChatId(chat.bin())),
    _chatConference => ConferenceChat(ConferenceId(chat.bin())),
    _ => null,
  },
  (_) => throw const FormatException('Unknown chat kind'),
);

// Encode each content type as `[tag, [fields]]` (or `[tag, field]` when it has
// only a single field).
ArrayWriter _heldAccounts(List<HeldAccount> accounts) {
  final list = ArrayWriter();
  for (final held in accounts) {
    list.array(
      ArrayWriter()
        ..bin(held.account.bytes)
        ..string(held.name)
        ..flag(held.home),
    );
  }
  return list;
}

ArrayWriter _encodeContent(EventContent content) {
  ArrayWriter of(int tag, ArrayWriter fields) =>
      ArrayWriter().uint(tag).array(fields);
  final f = ArrayWriter();
  return switch (content) {
    WantFriend(:final pk, :final requestMessage, :final nospam) => of(
      _tagWantFriend,
      f.bin(pk.bytes).optString(requestMessage).optUint(nospam?.value),
    ),
    UnwantFriend(:final pk) =>
      ArrayWriter().uint(_tagUnwantFriend).bin(pk.bytes),
    ReadUpTo(:final graph, :final event, :final rank) => of(
      _tagReadUpTo,
      f.bin(graph.bytes).bin(event.bytes).uint(rank),
    ),
    FriendRequested(:final pk, :final message) => of(
      _tagFriendRequested,
      f.bin(pk.bytes).string(message),
    ),
    MergeChat(
      :final chat,
      :final bot,
      :final into,
      :final intoBot,
      :final merged,
    ) =>
      of(
        _tagMergeChat,
        f
            .array(encodeChat(chat))
            .bin(bot.bytes)
            .array(encodeChat(into))
            .bin(intoBot.bytes)
            .flag(merged),
      ),
    RelayBot(:final chat, :final bot, :final relays) => of(
      _tagRelayBot,
      f.array(encodeChat(chat)).bin(bot.bytes).flag(relays),
    ),
    FactContent(:final subject, :final value) => of(
      _tagFact,
      encodeFact(subject, value),
    ),
    Wish(:final subject, :final value) => of(
      _tagWant,
      encodeFact(subject, value),
    ),
    ChatInvite(:final from, :final kind, :final name, :final invite) => of(
      _tagChatInvite,
      f.bin(from.bytes).uint(_chatKindValue(kind)).string(name).bin(invite),
    ),
    AnswerInvite(:final invite, :final join, :final password) => of(
      _tagAnswerInvite,
      f.bin(invite.bytes).flag(join).optString(password),
    ),
    InviteJoined(:final invite, :final chat, :final needsPassword) => of(
      _tagInviteJoined,
      f
          .bin(invite.bytes)
          .optArray(chat == null ? null : encodeChat(chat))
          .flag(needsPassword),
    ),
    Received(:final from, :final sender, :final message, :final kind) => of(
      _tagReceived,
      f.optBin(from?.bytes).string(sender).bin(message).uint(_kindValue(kind)),
    ),
    Send(:final sender, :final message, :final kind) => of(
      _tagSend,
      f.string(sender).bin(message).uint(_kindValue(kind)),
    ),
    ReceivedPrivately(
      :final from,
      :final sender,
      :final message,
      :final kind,
    ) =>
      of(
        _tagReceivedPrivately,
        f.bin(from.bytes).string(sender).bin(message).uint(_kindValue(kind)),
      ),
    SendPrivately(:final to, :final sender, :final message, :final kind) => of(
      _tagSendPrivately,
      f.bin(to.bytes).string(sender).bin(message).uint(_kindValue(kind)),
    ),
    PeerJoined(:final peer, :final name) => of(
      _tagPeerJoined,
      f.bin(peer.bytes).string(name),
    ),
    PeerLeft(:final peer, :final name) => of(
      _tagPeerLeft,
      f.bin(peer.bytes).string(name),
    ),
    PeerRenamed(:final peer, :final old, :final name) => of(
      _tagPeerRenamed,
      f.bin(peer.bytes).string(old).string(name),
    ),
    TopicSet(:final by, :final name, :final topic) => of(
      _tagTopicSet,
      f.optBin(by?.bytes).string(name).string(topic),
    ),
    TitleSet(:final by, :final name, :final title) => of(
      _tagTitleSet,
      f.optBin(by?.bytes).string(name).string(title),
    ),
    Moderated(
      :final by,
      :final name,
      :final peer,
      :final peerName,
      :final role,
    ) =>
      of(
        _tagModerated,
        f
            .optBin(by?.bytes)
            .string(name)
            .optBin(peer?.bytes)
            .string(peerName)
            .optUint(role?.index),
      ),
    Refused(:final event, :final reason) => of(
      _tagRefused,
      f.bin(event.bytes).string(reason),
    ),
    Sent(:final intent) => ArrayWriter().uint(_tagSent).bin(intent.bytes),
    Delivered(:final intent) =>
      ArrayWriter().uint(_tagDelivered).bin(intent.bytes),
    Notice(:final text) => ArrayWriter().uint(_tagNotice).string(text),
    FileStarted(
      :final sender,
      :final fileId,
      :final name,
      :final size,
      :final incoming,
      :final blob,
    ) =>
      of(
        _tagFileStarted,
        f
            .string(sender)
            .optBin(fileId?.bytes)
            .string(name)
            .uint(size)
            .flag(incoming)
            .optBin(blob?.bytes),
      ),
    FileEnded(:final file, :final ok, :final blob) => of(
      _tagFileEnded,
      f.bin(file.bytes).flag(ok).optBin(blob?.bytes),
    ),
    FileAnswered(:final file, :final accepted) => of(
      _tagFileAnswered,
      f.bin(file.bytes).flag(accepted),
    ),
    Call(:final sender, :final incoming, :final video) => of(
      _tagCall,
      f.string(sender).flag(incoming).flag(video),
    ),
    CallEnded(:final call, :final duration, :final declined) => of(
      _tagCallEnded,
      f.bin(call.bytes).optUint(duration?.inMilliseconds).flag(declined),
    ),
    SettingContent(:final scope, :final setting) => of(
      _tagSetting,
      addSetting(addScope(f, scope), setting),
    ),
    ClearSetting(:final scope, :final kind) => of(
      _tagClearSetting,
      addScope(f, scope).uint(kind),
    ),
    DeviceContent(:final pk, :final name) => of(
      _tagDevice,
      f.bin(pk.bytes).string(name),
    ),
    DeviceGone(:final pk) => ArrayWriter().uint(_tagDeviceGone).bin(pk.bytes),
    NewChat(:final kind, :final name, :final privacy) => of(
      _tagNewChat,
      f.uint(_chatKindValue(kind)).string(name).uint(privacy.index),
    ),
    JoinChat(:final chatId, :final password) => of(
      _tagJoinChat,
      f.bin(chatId.bytes).optString(password),
    ),
    InviteToChat(:final chat, :final friend) => of(
      _tagInviteToChat,
      f.array(encodeChat(chat)).bin(friend.bytes),
    ),
    ChatJoined(:final intent, :final chat) => of(
      _tagChatJoined,
      f.bin(intent.bytes).optArray(chat == null ? null : encodeChat(chat)),
    ),
    PushEndpointContent(
      :final device,
      :final url,
      :final key,
      :final auth,
      :final preview,
    ) =>
      of(
        _tagPushEndpoint,
        f.bin(device.bytes).string(url).bin(key).bin(auth).flag(preview),
      ),
    DeviceInfoContent(
      :final device,
      :final app,
      :final host,
      :final os,
      :final accounts,
    ) =>
      of(
        _tagDeviceInfo,
        f
            .bin(device.bytes)
            .string(app)
            .string(host)
            .string(os)
            .array(_heldAccounts(accounts)),
      ),
    // Never re-encoded; stores retain the exact bytes received.
    UnknownContent(:final tag) => ArrayWriter().uint(tag),
  };
}

EventContent _decodeContent(Fields event) => event.variant<EventContent>(
  (tag, c) => switch (tag) {
    _tagWantFriend => c.fields(
      (f) => WantFriend(
        pk: PublicKey(f.bin()),
        requestMessage: f.optString(),
        nospam: switch (f.optUint()) {
          final nospam? => ToxAddressNospam(nospam),
          null => null,
        },
      ),
    ),
    _tagUnwantFriend => UnwantFriend(pk: PublicKey(c.bin())),
    _tagReadUpTo => c.fields(
      (f) => ReadUpTo(
        graph: GraphId(f.bin()),
        event: EventId(f.bin()),
        rank: f.uint(),
      ),
    ),
    _tagFriendRequested => c.fields(
      (f) => FriendRequested(pk: PublicKey(f.bin()), message: f.string()),
    ),
    _tagMergeChat => c.fields(
      (f) => MergeChat(
        chat: decodeChat(f),
        bot: PublicKey(f.bin()),
        into: decodeChat(f),
        intoBot: PublicKey(f.bin()),
        merged: f.flag(),
      ),
    ),
    _tagRelayBot => c.fields(
      (f) => RelayBot(
        chat: decodeChat(f),
        bot: PublicKey(f.bin()),
        relays: f.flag(),
      ),
    ),
    _tagFact => c.fields((f) {
      final (subject, value) = readFact(f);
      return FactContent(subject: subject, value: value);
    }),
    _tagWant => c.fields((f) {
      final (subject, value) = readFact(f);
      return Wish(subject: subject, value: value);
    }),
    _tagChatInvite => c.fields((f) {
      final from = PublicKey(f.bin());
      // Ignore invites for chat kinds this version does not support.
      final kind = _chatKindOf(f.uint());
      final name = f.string();
      final invite = f.bin();
      return kind == null
          ? null
          : ChatInvite(from: from, kind: kind, name: name, invite: invite);
    }),
    _tagAnswerInvite => c.fields(
      (f) => AnswerInvite(
        invite: EventId(f.bin()),
        join: f.flag(),
        password: f.optString(),
      ),
    ),
    _tagInviteJoined => c.fields(
      (f) => InviteJoined(
        invite: EventId(f.bin()),
        chat: f.opt(decodeChat),
        needsPassword: f.laterFlag(),
      ),
    ),
    _tagReceived => c.fields((f) {
      final from = f.optBin();
      return Received(
        from: from == null ? null : PublicKey(from),
        sender: f.string(),
        message: f.bin(),
        kind: _kindOf(f.uint()),
      );
    }),
    _tagSend => c.fields(
      (f) =>
          Send(sender: f.string(), message: f.bin(), kind: _kindOf(f.uint())),
    ),
    _tagReceivedPrivately => c.fields(
      (f) => ReceivedPrivately(
        from: PublicKey(f.bin()),
        sender: f.string(),
        message: f.bin(),
        kind: _kindOf(f.uint()),
      ),
    ),
    _tagSendPrivately => c.fields(
      (f) => SendPrivately(
        to: PublicKey(f.bin()),
        sender: f.string(),
        message: f.bin(),
        kind: _kindOf(f.uint()),
      ),
    ),
    _tagPeerJoined => c.fields(
      (f) => PeerJoined(peer: PublicKey(f.bin()), name: f.string()),
    ),
    _tagPeerLeft => c.fields(
      (f) => PeerLeft(peer: PublicKey(f.bin()), name: f.string()),
    ),
    _tagPeerRenamed => c.fields(
      (f) => PeerRenamed(
        peer: PublicKey(f.bin()),
        old: f.string(),
        name: f.string(),
      ),
    ),
    _tagTopicSet => c.fields(
      (f) => TopicSet(by: _key(f), name: f.string(), topic: f.string()),
    ),
    _tagTitleSet => c.fields(
      (f) => TitleSet(by: _key(f), name: f.string(), title: f.string()),
    ),
    // Ignore unknown role values from newer versions.
    _tagModerated => c.fields((f) {
      final by = _key(f);
      final name = f.string();
      final peer = _key(f);
      final peerName = f.string();
      final role = f.opt((v) => (known: knownEnum(Role.values, v)));
      return role != null && role.known == null
          ? null
          : Moderated(
              by: by,
              name: name,
              peer: peer,
              peerName: peerName,
              role: role?.known,
            );
    }),
    _tagRefused => c.fields(
      (f) => Refused(event: EventId(f.bin()), reason: f.string()),
    ),
    _tagSent => Sent(intent: EventId(c.bin())),
    _tagDelivered => Delivered(intent: EventId(c.bin())),
    _tagNotice => Notice(text: c.string()),
    _tagFileStarted => c.fields((f) {
      final sender = f.string();
      final fileId = f.optBin();
      return FileStarted(
        sender: sender,
        fileId: fileId == null ? null : FileId(fileId),
        name: f.string(),
        size: f.uint(),
        incoming: f.flag(),
        blob: _blob(f),
      );
    }),
    _tagFileEnded => c.fields(
      (f) => FileEnded(file: EventId(f.bin()), ok: f.flag(), blob: _blob(f)),
    ),
    _tagFileAnswered => c.fields(
      (f) => FileAnswered(file: EventId(f.bin()), accepted: f.flag()),
    ),
    _tagCall => c.fields(
      (f) => Call(sender: f.string(), incoming: f.flag(), video: f.flag()),
    ),
    _tagCallEnded => c.fields(
      (f) => CallEnded(
        call: EventId(f.bin()),
        duration: switch (f.optUint()) {
          final ms? => Duration(milliseconds: ms),
          null => null,
        },
        declined: f.laterFlag(),
      ),
    ),
    _tagSetting => c.fields(
      (f) => SettingContent(scope: readScope(f), setting: readSetting(f)),
    ),
    _tagClearSetting => c.fields(
      (f) => ClearSetting(scope: readScope(f), kind: f.uint()),
    ),
    _tagDevice => c.fields(
      (f) => DeviceContent(pk: PublicKey(f.bin()), name: f.string()),
    ),
    _tagDeviceGone => DeviceGone(pk: PublicKey(c.bin())),
    // Ignore chat creation events with an unknown kind or privacy setting.
    _tagNewChat => c.fields((f) {
      final kind = _chatKindOf(f.uint());
      final name = f.string();
      final privacy = switch (f.uint()) {
        final p when p < Privacy.values.length => Privacy.values[p],
        _ => null,
      };
      return kind == null || privacy == null
          ? null
          : NewChat(kind: kind, name: name, privacy: privacy);
    }),
    _tagJoinChat => c.fields(
      (f) => JoinChat(chatId: GroupChatId(f.bin()), password: f.optString()),
    ),
    _tagInviteToChat => c.fields(
      (f) => InviteToChat(chat: decodeChat(f), friend: PublicKey(f.bin())),
    ),
    _tagChatJoined => c.fields(
      (f) => ChatJoined(intent: EventId(f.bin()), chat: f.opt(decodeChat)),
    ),
    _tagPushEndpoint => c.fields(
      (f) => PushEndpointContent(
        device: PublicKey(f.bin()),
        url: f.string(),
        key: f.bin(),
        auth: f.bin(),
        preview: f.laterFlag(),
      ),
    ),
    _tagDeviceInfo => c.fields(
      (f) => DeviceInfoContent(
        device: PublicKey(f.bin()),
        app: f.string(),
        host: f.string(),
        os: f.string(),
        accounts: f.list(
          (list) => list.fields(
            (held) => HeldAccount(
              account: PublicKey(held.bin()),
              name: held.string(),
              home: held.flag(),
            ),
          ),
        ),
      ),
    ),
    _ => null,
  },
  UnknownContent.new,
);

@freezed
abstract class SyncEvent with _$SyncEvent {
  const factory SyncEvent({
    required GraphId graph,
    required PublicKey author,
    required List<EventId> parents,
    required int rank,
    // Timestamp in milliseconds since the Unix epoch (author clock).
    required int time,
    required EventContent content,
  }) = _SyncEvent;

  /// Decode `[version, event]` strictly because the raw bytes determine the ID.
  factory SyncEvent.decode(Uint8List bytes) => decodeExact(bytes, (unpacker) {
    final versioned = Fields(unpacker);
    if (versioned.uint() != eventVersion) {
      throw const FormatException('Unknown event version');
    }
    final event = versioned.fields(
      (e) => SyncEvent(
        graph: GraphId(e.bin()),
        author: PublicKey(e.bin()),
        parents: e.list((list) => EventId(list.bin())),
        rank: e.uint(),
        time: checkTime(e.sint()),
        content: _decodeContent(e),
      ),
    );
    versioned.exact();
    return event;
  });

  const SyncEvent._();

  Uint8List encode() {
    final parentList = ArrayWriter();
    for (final parent in parents) {
      parentList.bin(parent.bytes);
    }
    return (ArrayWriter()
          ..uint(eventVersion)
          ..array(
            ArrayWriter()
              ..bin(graph.bytes)
              ..bin(author.bytes)
              ..array(parentList)
              ..uint(rank)
              ..sint(time)
              ..array(_encodeContent(content)),
          ))
        .encode();
  }
}

/// Converts event content using the sync protocol encoding for database
/// storage.
final class EventContentConverter
    extends TypeConverter<EventContent, Uint8List> {
  const EventContentConverter();

  @override
  EventContent fromSql(Uint8List fromDb) => decodeExact(fromDb, (unpacker) {
    final fields = Fields(unpacker);
    final content = _decodeContent(fields);
    fields.exact();
    return content;
  });

  @override
  Uint8List toSql(EventContent value) =>
      (ArrayWriter()..array(_encodeContent(value))).encode();
}
