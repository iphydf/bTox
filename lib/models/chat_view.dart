import 'package:btox/models/content.dart';
import 'package:btox/models/crypto.dart';
import 'package:btox/models/id.dart';
import 'package:btox/models/persistence.dart';
import 'package:btox/sync/event.dart';
import 'package:btox/sync/fact.dart';
import 'package:btox/sync/setting.dart';
import 'package:freezed_annotation/freezed_annotation.dart';

part 'chat_view.freezed.dart';

enum ChatContentState { none, pending, sent, delivered, seen, failed }

/// Identifies a chat within a profile by its account graph ID.
@freezed
abstract class ChatRef with _$ChatRef {
  const factory ChatRef(Id<Profiles> profile, GraphId graph) = _ChatRef;

  const ChatRef._();

  /// Names the chat in notifications and between isolates.
  String get key => '${profile.value}:${graph.toJson()}';

  static ChatRef? ofKey(String key) {
    try {
      return switch (key.split(':')) {
        [final profile, final graph] when graph.length == 2 * GraphId.kLength =>
          ChatRef(Id(int.parse(profile)), GraphId.fromJson(graph)),
        _ => null,
      };
    } on FormatException {
      return null;
    }
  }
}

@freezed
abstract class ChatSummary with _$ChatSummary {
  const factory ChatSummary({
    required ChatRef ref,
    String? name,
    // Key used to generate the identicon.
    required CryptoBytes key,
    // Friends only. The image is in `avatars`.
    BlobId? avatar,
    // Null for chats without online status (such as groups).
    bool? online,
    @Default(false) bool typing,
    // Friends only.
    UserStatus? status,
    // Status message for friends, topic for groups.
    @Default('') String about,
    @Default(0) int unread,
    // Set if currently muted.
    Mute? mute,
    ChatEntry? last,
    // Current unsent draft preview shown in the chat list.
    Content? draft,
    // True if the friend was removed or the chat was left (history remains
    // visible).
    @Default(false) bool closed,
  }) = _ChatSummary;

  const ChatSummary._();

  ChatId? get chatId => switch (key) {
    final GroupChatId id => GroupChat(id),
    final ConferenceId id => ConferenceChat(id),
    _ => null,
  };
}

@freezed
abstract class FileProgress with _$FileProgress {
  const factory FileProgress({
    FileState? state,
    int? transferred,
    // Set where this device runs the transfer, so it can be accepted.
    Id<Transfers>? transfer,
    // Blob ID to fetch a linked account file from the home device.
    BlobId? blob,
  }) = _FileProgress;
}

@freezed
abstract class ChatEntry with _$ChatEntry {
  const factory ChatEntry({
    required EventId event,
    // Sender name displayed for incoming group messages.
    String? sender,
    // Public key of the sender in a group when provided by Tox. Null for
    // bot-relayed messages because only the sender name is known.
    PublicKey? from,
    required bool mine,
    required Content content,
    required DateTime timestamp,
    @Default(ChatContentState.none) ChatContentState state,
    // Timestamp when an outgoing message or file was delivered.
    DateTime? delivered,
    FileProgress? file,
    // True for system notices like joins or leaves, not user messages.
    @Default(false) bool notice,
    // The underlying event for a notice, formatted for display by [noticeText].
    EventContent? happened,
    // The other member of a private message in a group.
    PublicKey? privately,
    // Sent with `/me`.
    @Default(false) bool action,
  }) = _ChatEntry;

  const ChatEntry._();

  bool get forwardable => switch (content) {
    FileContent(:final path) =>
      path.isNotEmpty && (mine || file?.state == FileState.done),
    final content => messageTextOf(content) != null,
  };

  /// Delivery state of an outgoing message. Files are only marked sent or
  /// delivered once fully transferred.
  ChatContentState get delivery => switch ((file, mine)) {
    (null, _) => state,
    (FileProgress(state: FileState.active), true) => ChatContentState.pending,
    (FileProgress(state: FileState.done), true) =>
      delivered == null ? ChatContentState.sent : ChatContentState.delivered,
    _ => ChatContentState.none,
  };
}
