// ignore_for_file: recursive_getters
// No running of this code, it's only for Drift's code generator.
// coverage:ignore-file

import 'package:btox/models/app_defaults.dart';
import 'package:btox/models/content.dart';
import 'package:btox/models/crypto.dart';
import 'package:btox/models/id.dart';
import 'package:btox/models/profile_settings.dart';
import 'package:btox/sync/event.dart';
import 'package:btox/sync/fact.dart';
import 'package:drift/drift.dart';

/// State of a file transfer. Incoming files are offered until accepted. If an
/// incoming transfer stops before finishing, it stays paused until sent again.
enum FileState { offered, active, done, cancelled, paused }

/// The choice of how bTox gets new messages while it's closed.
enum WhileClosed {
  /// Keeps every account online.
  stayOnline,

  /// Goes offline. The homes of linked accounts wake it through the push app.
  wake,

  /// Goes offline.
  offline,
}

abstract class AppSettings extends Table {
  IntColumn get id => integer()();
  TextColumn get whileClosed => textEnum<WhileClosed>().withDefault(
    Constant(WhileClosed.stayOnline.name),
  )();
  // The UnifiedPush distributor that wakes bTox, by package name.
  TextColumn get pushApp => text().nullable()();
  // The Web Push endpoint from the push app, and the P-256 key and auth secret
  // for it.
  TextColumn get pushUrl => text().nullable()();
  BlobColumn get pushKey => blob().nullable()();
  BlobColumn get pushAuth => blob().nullable()();
  // Larger incoming files wait until accepted.
  IntColumn get autoAcceptFileSize =>
      integer().withDefault(const Constant(defaultAutoAcceptFileSize))();
  // The profile currently displayed in the UI.
  IntColumn get currentProfile =>
      integer().map(const IdConverter<Profiles>()).nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

/// The pushes that woke this device. The background service takes them. A push
/// has no content.
@DataClassName('Push')
abstract class Pushes extends Table {
  IntColumn get id => integer().autoIncrement()();
}

/// Pending UI actions queued as events for the background service to write.
/// They target [graph] (or the account graph when null).
@DataClassName('StoredIntent')
abstract class Intents extends Table {
  IntColumn get id =>
      integer().autoIncrement().map(const IdConverter<Intents>())();
  IntColumn get profileId =>
      integer().references(Profiles, #id).map(const IdConverter<Profiles>())();
  TextColumn get graph =>
      text().map(const HexConverter(GraphId.fromJson)).nullable()();
  BlobColumn get content => blob().map(const EventContentConverter())();
  // Also delete the chat when removing a friend.
  BoolColumn get deleteChat => boolean().withDefault(const Constant(false))();
}

/// Stores the next event rank for chats deleted on this device. This places new
/// events after earlier read markers.
abstract class DeletedChats extends Table {
  IntColumn get profileId =>
      integer().references(Profiles, #id).map(const IdConverter<Profiles>())();
  TextColumn get graph => text().map(const HexConverter(GraphId.fromJson))();
  IntColumn get rank => integer()();

  @override
  Set<Column> get primaryKey => {profileId, graph};
}

/// Saved keys and state needed for this device to rejoin a group as the same
/// member.
abstract class GroupMemberships extends Table {
  IntColumn get profileId =>
      integer().references(Profiles, #id).map(const IdConverter<Profiles>())();
  TextColumn get chatId =>
      text().map(const HexConverter(GroupChatId.fromJson))();
  TextColumn get selfSecretKey =>
      text().map(const HexConverter(GroupSecretKey.fromJson))();
  // Null unless we are the group founder.
  TextColumn get chatSecretKey =>
      text().map(const HexConverter(GroupSecretKey.fromJson)).nullable()();
  TextColumn get privacy => textEnum<Privacy>()();
  TextColumn get password => text()();
  // Null until a peer sends the group settings. This lets us restore the group
  // even when no other peer is online.
  BlobColumn get state => blob().nullable()();

  @override
  Set<Column> get primaryKey => {profileId, chatId};
}

/// Tracks how many parts of a split message have been delivered, so we can
/// resume sending the rest after a restart.
abstract class DeliveredParts extends Table {
  IntColumn get profileId =>
      integer().references(Profiles, #id).map(const IdConverter<Profiles>())();
  TextColumn get event => text().map(const HexConverter(EventId.fromJson))();
  IntColumn get parts => integer()();

  @override
  Set<Column> get primaryKey => {profileId, event};
}

/// File transfers between local Tox and the attachments directory, linked to
/// the triggering event. A transfer without an event has not been sent yet.
abstract class Transfers extends Table {
  IntColumn get id =>
      integer().autoIncrement().map(const IdConverter<Transfers>())();
  IntColumn get profileId =>
      integer().references(Profiles, #id).map(const IdConverter<Profiles>())();
  TextColumn get graph => text().map(const HexConverter(GraphId.fromJson))();
  TextColumn get event =>
      text().map(const HexConverter(EventId.fromJson)).nullable()();
  BoolColumn get incoming => boolean()();
  TextColumn get name => text()();
  IntColumn get size => integer()();
  TextColumn get path => text()();
  TextColumn get state => textEnum<FileState>()();
  IntColumn get transferred => integer().withDefault(const Constant(0))();
  // Blob ID for a linked account file transferred between this device and the
  // home device.
  TextColumn get blobId =>
      text().map(const HexConverter(BlobId.fromJson)).nullable()();
  // The Tox file ID assigned by the friend for an incoming file.
  TextColumn get fileId =>
      text().map(const HexConverter(FileId.fromJson)).nullable()();
}

/// Transient state reported by Tox while running (such as online status and
/// chat members). Stores one row per subject and value kind.
abstract class LiveFacts extends Table {
  IntColumn get profileId =>
      integer().references(Profiles, #id).map(const IdConverter<Profiles>())();
  // Encoded using the sync protocol format.
  BlobColumn get subject => blob()();
  IntColumn get kind => integer()();
  BlobColumn get fact => blob()();

  @override
  Set<Column> get primaryKey => {profileId, subject, kind};
}

abstract class Profiles extends Table {
  IntColumn get id =>
      integer().autoIncrement().map(const IdConverter<Profiles>())();

  BoolColumn get signedIn => boolean().withDefault(const Constant(false))();
  TextColumn get settings => text().map(const ProfileSettingsConverter())();

  TextColumn get secretKey => text()
      .check(secretKey.length.equals(SecretKey.kLength * 2))
      .map(const HexConverter(SecretKey.fromJson))();
  TextColumn get publicKey => text()
      .check(publicKey.length.equals(PublicKey.kLength * 2))
      .map(const HexConverter(PublicKey.fromJson))();
  IntColumn get nospam => integer()
      .check(nospam.isBetweenValues(0, 0xFFFFFFFF))
      .map(const NospamConverter())();

  // For an account linked from another device: that device.
  TextColumn get home =>
      text().map(const HexConverter(ToxAddress.fromString)).nullable()();
  // Message included with the friend request to the home device until it first
  // comes online.
  TextColumn get pairingMessage => text().nullable()();
}

@DataClassName('StoredEvent')
@TableIndex(name: 'sync_events_graph', columns: {#profileId, #graph})
@TableIndex(
  name: 'sync_events_shown',
  columns: {#profileId, #shown, #graph, #rank},
)
abstract class SyncEvents extends Table {
  IntColumn get profileId =>
      integer().references(Profiles, #id).map(const IdConverter<Profiles>())();
  TextColumn get id => text().map(const HexConverter(EventId.fromJson))();
  TextColumn get graph => text().map(const HexConverter(GraphId.fromJson))();
  IntColumn get rank => integer()();
  // True for incoming messages or files, counted as unread until the account
  // reads past this event.
  BoolColumn get received => boolean()();
  // Whether this event produces a visible chat entry (used to find the latest
  // chat message).
  BoolColumn get shown => boolean().withDefault(const Constant(false))();
  BlobColumn get bytes => blob()();

  @override
  Set<Column> get primaryKey => {profileId, id};
}

/// Highest event rank already notified for a linked chat on this device. Ranks
/// remain stable when events sync again.
@DataClassName('NotifiedUpTo')
abstract class LinkedNotified extends Table {
  IntColumn get profileId =>
      integer().references(Profiles, #id).map(const IdConverter<Profiles>())();
  TextColumn get graph => text().map(const HexConverter(GraphId.fromJson))();
  IntColumn get rank => integer()();

  @override
  Set<Column> get primaryKey => {profileId, graph};
}

/// Latest event read in a chat on this device. The background service records
/// this when it is ahead of synced account state.
abstract class ChatReads extends Table {
  IntColumn get profileId =>
      integer().references(Profiles, #id).map(const IdConverter<Profiles>())();
  TextColumn get graph => text().map(const HexConverter(GraphId.fromJson))();
  TextColumn get event => text().map(const HexConverter(EventId.fromJson))();
  IntColumn get rank => integer()();

  @override
  Set<Column> get primaryKey => {profileId, graph};
}

/// Unsent message draft saved locally for a chat on this device.
@DataClassName('StoredDraft')
abstract class ChatDrafts extends Table {
  IntColumn get profileId =>
      integer().references(Profiles, #id).map(const IdConverter<Profiles>())();
  TextColumn get graph => text().map(const HexConverter(GraphId.fromJson))();
  TextColumn get message => text()();
  TextColumn get attachments => text().map(const ContentListConverter())();
  TextColumn get replyingTo =>
      text().map(const ContentConverter()).nullable()();

  @override
  Set<Column> get primaryKey => {profileId, graph};
}

@DataClassName('StoredAvatar')
abstract class Avatars extends Table {
  IntColumn get profileId =>
      integer().references(Profiles, #id).map(const IdConverter<Profiles>())();
  TextColumn get blobId => text().map(const HexConverter(BlobId.fromJson))();
  BlobColumn get bytes => blob()();

  @override
  Set<Column> get primaryKey => {profileId, blobId};
}
