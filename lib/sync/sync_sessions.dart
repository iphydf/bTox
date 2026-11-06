import 'dart:async';
import 'dart:collection';
import 'dart:math';
import 'dart:typed_data';

import 'package:btox/attachments/attachments.dart';
import 'package:btox/db/database.dart';
import 'package:btox/logger.dart';
import 'package:btox/messages/message_text.dart';
import 'package:btox/models/app_defaults.dart';
import 'package:btox/models/chat_log.dart';
import 'package:btox/models/chat_merge.dart';
import 'package:btox/models/chat_view.dart';
import 'package:btox/models/crypto.dart';
import 'package:btox/models/id.dart';
import 'package:btox/models/persistence.dart';
import 'package:btox/sync/account.dart';
import 'package:btox/sync/avatar_files.dart';
import 'package:btox/sync/event.dart';
import 'package:btox/sync/fact.dart';
import 'package:btox/sync/frames.dart';
import 'package:btox/sync/intents.dart';
import 'package:btox/sync/linked_files.dart';
import 'package:btox/sync/replica.dart';
import 'package:btox/sync/session_message.dart';
import 'package:btox/sync/setting.dart';
import 'package:btox/sync/store.dart';
import 'package:clock/clock.dart';
import 'package:toxcore/bytes.dart';
import 'package:toxcore/tox.dart' hide Connection;

const _logger = Logger(['SyncSessions']);

const _retryDelay = Duration(milliseconds: 50);

/// The sync protocol over Tox: Hello with every online friend and, for a
/// linked account, the session with its home device. A [Replica] decides;
/// this stores and sends.
final class SyncSessions {
  final Database _db;
  final Tox _tox;
  final AvatarFiles _avatars;
  final Id<Profiles> _profileId;
  final Future<String> Function() _directory;
  final _incoming = <FriendNumber, Reassembler>{};
  final _outbox = <FriendNumber, Queue<Uint8List>>{};
  Timer? _retry;

  /// Message text formatting settings.
  var texts = MessageTexts.plain;
  final _echoes = <GraphId, Echoes>{};

  /// Callback for live facts from the home device. When `all` is true, the list
  /// contains all current facts (empty when offline).
  void Function(List<Fact> facts, {required bool all})? onLiveFacts;

  PublicKey? _home;
  Replica? _replica;
  LinkedFiles? _files;
  var _autoAcceptSize = defaultAutoAcceptFileSize;
  var _loaded = false;
  // Highest notified event rank per chat (null until loaded).
  Map<GraphId, int>? _notified;
  FriendNumber? _homeFriend;
  // The connection of the home in this session.
  var _homeConnection = Connection.none;

  EventWriter? _writer;
  // The push endpoint for this device. We ask the home for it once after each
  // disagreement with the account.
  AccountPushEndpoint? _wakeAt;
  var _askedToWake = false;
  // Self-description of this device. We send it to a home that takes it once
  // after each disagreement with the account.
  AccountDeviceInfo? _describedAs;
  var _askedToDescribe = false;
  // We save taken events one after another here. Replies to the home wait for
  // this because they confirm events.
  var _saved = Future<void>.value();
  var _intents = const <StoredIntent>[];
  var _reads = const <ChatRead>[];
  var _transfers = const <Transfer>[];

  // Callback to display new unread messages in a linked chat.
  final void Function(
    ChatRef chat,
    String? title,
    List<NotifiedMessage> messages,
    String? account,
  )?
  _notify;
  // Callback to dismiss a linked chat notification.
  final void Function(ChatRef chat)? _read;

  // Callback to report a chat invite by event ID (with the sender and account
  // names).
  final void Function(
    EventId id,
    AccountInvite invite,
    String? from,
    String? account,
  )?
  _invited;
  // Callback to dismiss a previous chat invite notification.
  final void Function(EventId id)? _uninvited;
  // Invites that may have been told of, until they're answered.
  final _invitesTold = <EventId>{};

  SyncSessions(
    this._db,
    this._tox,
    this._avatars,
    this._profileId, {
    Future<String> Function()? directory,
    void Function(ChatRef, String?, List<NotifiedMessage>, String?)? notify,
    void Function(ChatRef)? read,
    void Function(EventId, AccountInvite, String?, String?)? invited,
    void Function(EventId)? uninvited,
  }) : _directory = directory ?? (() async => ''),
       _notify = notify,
       _read = read,
       _invited = invited,
       _uninvited = uninvited;

  void dispose() {
    _retry?.cancel();
    _files?.dispose();
  }

  LinkedFiles? get files => _files;

  /// Friend number of the home device when online.
  FriendNumber? get homeFriend => _homeFriend;

  /// The connection of the home, or none without a session. Null if this
  /// account isn't linked.
  Connection? get homeConnection => _home == null ? null : _homeConnection;

  String? friendName(PublicKey friend) => _replica?.state.friends[friend]?.name;

  String get accountName => _replica?.state.name ?? '';

  void toHome(SessionMessage message) => _toHome([message]);

  /// Ask the home device for older history before the earliest local events in
  /// [chat] when the user scrolls back.
  void wantEarlier(GraphId chat) {
    if (_replica case final replica?) {
      _toHome([
        for (final graph
            in mergedChats(replica.state)[chat]?.sides.map((s) => s.graph) ??
                [chat])
          ...replica.older(graph),
      ]);
    }
  }

  /// Larger files of a linked account are fetched when asked for.
  set autoAcceptSize(int size) {
    _autoAcceptSize = size;
    _files?.autoAcceptSize = size;
  }

  /// Whether the linked account has caught up with the home in this session.
  bool get caughtUp => _loaded && (_replica?.caughtUp ?? false);

  /// The push endpoint for this device, or null for none.
  set wakeAt(AccountPushEndpoint? endpoint) {
    if (!_samePush(endpoint, _wakeAt)) {
      _wakeAt = endpoint;
      _askedToWake = false;
      _askToWake();
    }
  }

  /// Tells the home where to wake this device if the account says otherwise.
  void _askToWake() {
    final replica = _replica;
    if (replica == null || !_loaded) {
      return;
    }
    if (_samePush(replica.state.pushEndpoints[replica.device], _wakeAt)) {
      _askedToWake = false;
      return;
    }
    if (_askedToWake) {
      return;
    }
    _askedToWake = true;
    final wakeAt = _wakeAt;
    _logger.unawaited(
      'ask to be woken',
      _db.addIntent(
        _profileId,
        PushEndpointContent(
          device: replica.device,
          url: wakeAt?.url ?? '',
          key: wakeAt?.key ?? Uint8List(0),
          auth: wakeAt?.auth ?? Uint8List(0),
          preview: wakeAt?.preview ?? false,
        ),
      ),
    );
  }

  /// Self-description of this device: the app, the host and the system.
  set describedAs(AccountDeviceInfo? info) {
    if (info != _describedAs) {
      _describedAs = info;
      _askedToDescribe = false;
      describe();
    }
  }

  /// Describes this device to the account if the account says otherwise. We
  /// wait until we caught up with the home.
  void describe() {
    final replica = _replica;
    final info = _describedAs;
    if (replica == null || info == null || !caughtUp) {
      return;
    }
    if (replica.state.deviceInfos[replica.device] == info) {
      _askedToDescribe = false;
      return;
    }
    if (_askedToDescribe) {
      return;
    }
    _askedToDescribe = true;
    _logger.unawaited(
      'describe this device',
      _db.addIntent(
        _profileId,
        DeviceInfoContent(
          device: replica.device,
          app: info.app,
          host: info.host,
          os: info.os,
          accounts: info.accounts,
        ),
      ),
    );
  }

  static bool _samePush(AccountPushEndpoint? a, AccountPushEndpoint? b) =>
      a?.url == b?.url &&
      a?.preview == b?.preview &&
      _sameBytes(a?.key, b?.key) &&
      _sameBytes(a?.auth, b?.auth);

  static bool _sameBytes(Uint8List? a, Uint8List? b) =>
      a == null || b == null ? a == b : compareBytes(a, b) == 0;

  /// Link this profile to replicate [home] (pass null for a plain profile).
  void link(PublicKey device, PublicKey? home) {
    if (home == _home) {
      return;
    }
    _home = home;
    _loaded = false;
    _askedToWake = false;
    _notified = null;
    _invitesTold.clear();
    final replica = _replica = home == null
        ? null
        : Replica(device: device, home: home);
    _files?.dispose();
    _files = home == null
        ? null
        : (LinkedFiles(
              _db,
              _tox,
              _avatars,
              _profileId,
              device,
              _directory,
              (message) => _toHome([message]),
            )
            ..autoAcceptSize = _autoAcceptSize
            ..transfersChanged(_transfers));
    _writer = replica == null
        ? null
        : EventWriter(_db, _profileId, replica.author, (event) {
            if (identical(replica, _replica)) {
              _toHome(replica.written(event));
              _withdrawInvites(replica);
              _askToWake();
              describe();
            }
          });
    if (replica != null) {
      _logger.unawaited('load sync events', _load(replica));
    }
  }

  Future<void> _load(Replica replica) async {
    final unreadable = <EventId>[];
    for (final bytes in await _db.getSyncEvents(_profileId)) {
      if (replica.load(bytes) is Rejected) {
        unreadable.add(EventId.of(bytes));
      }
    }
    if (unreadable.isNotEmpty) {
      _logger.w(
        'Dropping ${unreadable.length} unreadable events to sync again',
      );
      await _db.dropSyncEvents(_profileId, unreadable);
    }
    final notified = await _db.getLinkedNotified(_profileId);
    if (identical(replica, _replica)) {
      _notified = notified;
      _loaded = true;
      // An earlier run may have told of these.
      _invitesTold.addAll([
        for (final MapEntry(key: id, value: invite)
            in replica.state.invites.entries)
          if (invite.status == InviteStatus.pending) id,
      ]);
      _logger.unawaited('write events', _writeEvents());
      _logger.unawaited(
        'fetch files',
        _files!.fetchEnded(replica.store, [
          for (final graph in replica.store.graphs)
            ...replica.store.eventsIn(graph),
        ], _friendChats(replica)),
      );
      _fetchAvatars(replica);
      _askToWake();
      describe();
    }
  }

  Set<GraphId> _friendChats(Replica replica) => {
    for (final pk in replica.state.friends.keys)
      GraphId.friend(replica.home, pk),
  };

  void _fetchAvatars(Replica replica) {
    final facts = replica.state.facts;
    _logger.unawaited(
      'fetch avatars',
      _files!.avatarsNamed({
        for (final subject in facts.subjects) ?facts.avatarOf(subject),
      }),
    );
  }

  void intentsChanged(List<StoredIntent> intents) {
    _intents = intents;
    _logger.unawaited('write events', _writeEvents());
  }

  void transfersChanged(List<Transfer> transfers) {
    _transfers = transfers;
    _files?.transfersChanged(transfers);
    _logger.unawaited('write events', _writeEvents());
  }

  void readsChanged(List<ChatRead> reads) {
    _reads = reads;
    _logger.unawaited('write events', _writeEvents());
  }

  Future<void> _writeEvents() async {
    final (replica, writer) = (_replica, _writer);
    if (replica == null || writer == null || !_loaded) {
      return;
    }
    String senderIn(GraphId chat) => replica.selfNameIn(chat) ?? '';
    // Any intent the home device would reject stays queued until the chat
    // returns.
    await writer.intents(
      _intents,
      replica.account,
      senderIn,
      canWrite: replica.canWrite,
    );
    await writer.files(
      [
        for (final transfer in _transfers)
          if (replica.canWrite(transfer.graph)) transfer,
      ],
      senderIn,
      blobOf,
    );
    final readMsgs = <SessionMessage>[];
    for (final read in _reads) {
      if (replica.canWrite(read.graph)) {
        readMsgs.addAll(replica.markRead(read.graph, read.rank, read.event));
      }
    }
    if (readMsgs.isNotEmpty) {
      _toHome(readMsgs);
    }
  }

  void online(FriendNumber friendNumber, PublicKey publicKey) {
    if (publicKey == _home) {
      _homeFriend = friendNumber;
    }
    // Send our Hello first on every connection, ahead of replies to an early
    // Hello received before Tox reported the friend online. Because no queued
    // frame has been sent yet, prepending cannot split a message.
    _send(
      friendNumber,
      publicKey == _home ? Replica.hello : const Hello(features: Features.none),
      first: true,
    );
  }

  void offline(FriendNumber friendNumber) {
    _incoming.remove(friendNumber);
    _outbox.remove(friendNumber);
    if (friendNumber == _homeFriend) {
      _homeFriend = null;
      _replica?.offline();
      _files?.session(null);
      _forgetLiveFacts();
    }
  }

  // Clear live facts because only the home device knows current Tox state.
  void _forgetLiveFacts() {
    _homeConnection = Connection.none;
    _logger.unawaited('forget live facts', _db.clearLiveFacts(_profileId));
    onLiveFacts?.call(const [], all: true);
  }

  void received(
    FriendNumber friendNumber,
    PublicKey publicKey,
    Uint8List packet,
  ) {
    final SessionMessage? message;
    try {
      final bytes = (_incoming[friendNumber] ??= Reassembler()).push(packet);
      if (bytes == null) {
        return;
      }
      message = SessionMessage.decode(bytes);
    } on FormatException catch (e) {
      _logger.w('Dropped sync message from friend $friendNumber: $e');
      return;
    }
    if (message == null) {
      return;
    }
    if (message case Hello(:final version, :final features)) {
      _logger.i(
        'Friend $friendNumber speaks sync v$version, features ${features.bits}',
      );
    }

    final replica = _replica;
    if (replica == null || publicKey != _home) {
      return;
    }
    // The home device can send messages before the Tox online callback.
    _homeFriend = friendNumber;
    if (message case FactsUpdate(
      :final facts,
      :final all,
    ) when replica.inSession) {
      for (final fact in facts) {
        if (fact case (AccountSubject(), ConnectionValue(:final connection))) {
          _homeConnection = connection;
        }
      }
      _logger.unawaited(
        'save live facts',
        _db.updateLiveFacts(_profileId, facts, all: all),
      );
      onLiveFacts?.call(facts, all: all);
      return;
    }
    if (message case WantBlob() || NoBlob() when replica.inSession) {
      _files?.received(message);
      return;
    }
    final (:replies, :added) = replica.received(message);
    if (message case ReadMarks(:final marks)) {
      for (final (graph, rank, event) in marks) {
        final cur = replica.readMarks[graph];
        if (cur != null && cur.$1 == rank && cur.$2 == event) {
          _logger.unawaited(
            'save read mark',
            _db.setRead(_profileId, graph, (rank, event)),
          );
        }
      }
      _unnotifyReadMarks(replica, marks);
    }
    if (message is Hello) {
      _files?.session(replica.inSession ? friendNumber : null);
      if (!replica.inSession) {
        _forgetLiveFacts();
      }
    }
    _took(replica, added);
    _logger.unawaited('reply', _saved.then((_) => _toHome(replies)));
  }

  void _took(Replica replica, List<NewEvent> added) {
    if (added.isEmpty) {
      return;
    }
    _saved = _saved
        .then((_) => _db.addSyncEvents(_profileId, added))
        .catchError((Object e) => _logger.e('Failed to save events: $e'));
    _notifyUnread(replica, added);
    _unnotifyRead(replica, added);
    _notifyInvites(replica, added);
    _withdrawInvites(replica);
    _logger.unawaited(
      'fetch files',
      _files!.fetchEnded(replica.store, [
        for (final (id, e, _) in added) (id, e),
      ], _friendChats(replica)),
    );
    _fetchAvatars(replica);
    _askToWake();
    describe();
  }

  /// Shows each chat's newest message past both how far it was read and how
  /// far it was notified, so history that syncs again stays quiet. In a chat
  /// never notified, only messages from after the pairing count. Merged chats
  /// notify as one, without [Echoes].
  void _notifyUnread(Replica replica, List<NewEvent> added) {
    final notified = _notified;
    final pairedAt = replica.pairedAt;
    if (notified == null || pairedAt == null) {
      return;
    }
    final merges = mergedChats(replica.state);
    final sides = _sidesOf(merges);
    final repeats = {
      for (final chat in {
        for (final (_, event, _) in added) ?sides[event.graph]?.chat,
      })
        ...(_echoes[chat] ??= Echoes()).update(merges[chat]!, [
          for (final side in merges[chat]!.sides)
            replica.store.eventsIn(side.graph),
        ]),
    };
    final unread = <GraphId, List<SyncEvent>>{};
    for (final (id, event, _) in added) {
      final graph = event.graph;
      final since = notified[graph];
      final readUpTo = max(
        replica.state.read[graph]?.$1 ?? -1,
        replica.readMarks[graph]?.$1 ?? -1,
      );
      if (isIncoming(event.content) &&
          event.rank > readUpTo &&
          (since == null ? event.time >= pairedAt : event.rank > since) &&
          !repeats.contains(id)) {
        (unread[graph] ??= []).add(event);
      }
    }
    final shown = <GraphId, List<SyncEvent>>{};
    for (final MapEntry(key: graph, value: events) in unread.entries) {
      final rank = events.map((event) => event.rank).reduce(max);
      notified[graph] = rank;
      _logger.unawaited(
        'save notified',
        _db.setLinkedNotified(_profileId, graph, rank),
      );
      (shown[sides[graph]?.chat ?? graph] ??= []).addAll(events);
    }
    for (final MapEntry(key: chat, value: events) in shown.entries) {
      events.sort((a, b) => a.time.compareTo(b.time));
      final listed = notifying(
        [
          for (final event in events)
            _listed(event, sides[event.graph]?.side.bots ?? const {}),
        ],
        replica.state.setting<Mute>(Scope.conversation(chat)),
        clock.now(),
        [
          for (final graph
              in merges[chat]?.sides.map((side) => side.graph) ?? [chat])
            ?replica.selfNameIn(graph),
        ],
      );
      if (listed.isNotEmpty) {
        _notify?.call(
          ChatRef(_profileId, chat),
          replica.nameOf(chat),
          listed,
          replica.state.name,
        );
      }
    }
  }

  /// Dismiss notifications when [added] advances a chat read marker to or past
  /// the notified rank (read elsewhere).
  void _unnotifyRead(Replica replica, List<NewEvent> added) {
    final notified = _notified;
    if (notified == null) {
      return;
    }
    final sides = _sidesOf(mergedChats(replica.state));
    for (final (_, event, _) in added) {
      if (event.content case ReadUpTo(
        :final graph,
        :final rank,
      ) when event.graph == replica.account) {
        if (notified[graph] case final shown? when rank >= shown) {
          _read?.call(ChatRef(_profileId, sides[graph]?.chat ?? graph));
        }
      }
    }
  }

  /// Dismiss notifications when incoming [marks] advance a chat read marker
  /// to or past the notified rank.
  void _unnotifyReadMarks(
    Replica replica,
    List<(GraphId, int, EventId)> marks,
  ) {
    final notified = _notified;
    if (notified == null) {
      return;
    }
    final sides = _sidesOf(mergedChats(replica.state));
    for (final (graph, rank, _) in marks) {
      if (notified[graph] case final shown? when rank >= shown) {
        _read?.call(ChatRef(_profileId, sides[graph]?.chat ?? graph));
      }
    }
  }

  /// The chat in which each side of [merges] shows, and as which side.
  static Map<GraphId, ({GraphId chat, MergeSide side})> _sidesOf(
    Map<GraphId, ChatMerge> merges,
  ) => {
    for (final MapEntry(key: chat, value: merge) in merges.entries)
      for (final side in merge.sides) side.graph: (chat: chat, side: side),
  };

  /// Format [event] for a notification (attaching the sender name for group and
  /// relayed bot messages).
  NotifiedMessage _listed(SyncEvent event, Set<PublicKey> bots) {
    final text = notificationText(event.content, event.graph, texts);
    final time = DateTime.fromMillisecondsSinceEpoch(event.time);
    return switch ((event.content, relayed(text))) {
      (Received(:final from?), (final name, final body))
          when bots.contains(from) =>
        (sender: name, text: body, time: time),
      (
        Received(from: _?, :final sender) || ReceivedPrivately(:final sender),
        _,
      ) =>
        (sender: sender, text: text, time: time),
      _ => (sender: null, text: text, time: time),
    };
  }

  /// Tells of the invites in [added] waiting for an answer, past how far the
  /// account was notified. In one never notified, it tells of those from
  /// after the pairing.
  void _notifyInvites(Replica replica, List<NewEvent> added) {
    final notified = _notified;
    final pairedAt = replica.pairedAt;
    if (notified == null || pairedAt == null) {
      return;
    }
    final state = replica.state;
    final since = notified[replica.account];
    var rank = since;
    for (final (id, event, _) in added) {
      if (state.invites[id] case final invite?
          when invite.status == InviteStatus.pending &&
              (since == null ? event.time >= pairedAt : event.rank > since)) {
        _invitesTold.add(id);
        _invited?.call(
          id,
          invite,
          state.friends[invite.from]?.name,
          state.name,
        );
        rank = max(rank ?? event.rank, event.rank);
      }
    }
    if (rank case final rank? when rank != since) {
      notified[replica.account] = rank;
      _logger.unawaited(
        'save notified',
        _db.setLinkedNotified(_profileId, replica.account, rank),
      );
    }
  }

  /// Takes back what was told of invites answered since, here or elsewhere.
  void _withdrawInvites(Replica replica) {
    _invitesTold.removeWhere((id) {
      final answered =
          replica.state.invites[id]?.status != InviteStatus.pending;
      if (answered) {
        _uninvited?.call(id);
      }
      return answered;
    });
  }

  void _toHome(List<SessionMessage> messages) {
    if (_homeFriend case final friendNumber?) {
      for (final message in messages) {
        _send(friendNumber, message);
      }
    }
  }

  void _send(
    FriendNumber friendNumber,
    SessionMessage message, {
    bool first = false,
  }) {
    final queue = _outbox.putIfAbsent(friendNumber, Queue.new);
    final packets = frames(message.encode());
    if (first) {
      packets.reversed.forEach(queue.addFirst);
    } else {
      queue.addAll(packets);
    }
    _flush();
  }

  void _flush() {
    _retry?.cancel();
    _retry = null;
    for (final MapEntry(key: friendNumber, value: queue) in _outbox.entries) {
      while (queue.isNotEmpty) {
        try {
          _tox.friendSendLosslessPacket(friendNumber, queue.first);
          queue.removeFirst();
        } on ApiException catch (e) {
          if (e.error == FriendCustomPacketError.sendq) {
            _retry ??= Timer(_retryDelay, _flush);
          } else if (e.error == FriendCustomPacketError.friendNotConnected) {
            // Leave replies queued until the friend is online (they answer
            // early messages).
          } else {
            _logger.w('Dropped sync messages to friend $friendNumber: $e');
            queue.clear();
          }
          break;
        }
      }
    }
    _outbox.removeWhere((_, queue) => queue.isEmpty);
  }
}
