import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:btox/attachments/attachments.dart';
import 'package:btox/calls/call_audio.dart';
import 'package:btox/calls/call_channel.dart';
import 'package:btox/calls/call_video.dart';
import 'package:btox/calls/calls.dart';
import 'package:btox/calls/plugin_call_media.dart';
import 'package:btox/calls/relay_protocol.dart';
import 'package:btox/calls/toxav_protocol.dart';
import 'package:btox/db/database.dart';
import 'package:btox/logger.dart';
import 'package:btox/messages/message_text.dart';
import 'package:btox/messages/split_message.dart';
import 'package:btox/models/chat_log.dart';
import 'package:btox/models/chat_view.dart';
import 'package:btox/models/connection_status.dart';
import 'package:btox/models/crypto.dart';
import 'package:btox/models/id.dart';
import 'package:btox/models/persistence.dart';
import 'package:btox/platform/any_platform.dart';
import 'package:btox/providers/attachments.dart';
import 'package:btox/providers/database.dart';
import 'package:btox/providers/device_name.dart';
import 'package:btox/providers/profiles.dart';
import 'package:btox/providers/tox.dart';
import 'package:btox/services/chat_channel.dart';
import 'package:btox/services/file_transfers.dart';
import 'package:btox/services/message_notifier.dart';
import 'package:btox/services/tox_facts.dart';
import 'package:btox/services/tox_groups.dart';
import 'package:btox/sync/account.dart';
import 'package:btox/sync/avatar_files.dart';
import 'package:btox/sync/event.dart';
import 'package:btox/sync/fact.dart';
import 'package:btox/sync/frames.dart';
import 'package:btox/sync/home.dart';
import 'package:btox/sync/setting.dart';
import 'package:btox/sync/sync_sessions.dart';
import 'package:clock/clock.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:toxcore/tox.dart' as toxcore show Connection;
import 'package:toxcore/tox.dart' hide Connection;
import 'package:toxcore/tox_constants.dart';
import 'package:toxcore/tox_events.dart';

part 'tox_sync.g.dart';

const _logger = Logger(['ToxSync']);

/// Only the Tox owner may watch this.
@riverpod
Future<ToxSync> toxSync(
  Ref ref,
  Id<Profiles> profileId,
  SecretKey secretKey,
  ToxAddressNospam nospam,
) async {
  final db = await ref.watch(databaseProvider.future);
  final tox = await ref.watch(toxProvider(secretKey, nospam).future);

  final sync = ToxSync(
    db,
    tox,
    profileId,
    maxMessageLength: toxMaxMessageLength,
    notifier: ref.watch(messageNotifierProvider),
    attachmentsDirectory: () => ref.read(attachmentsDirectoryProvider.future),
    callAudio: AnyPlatform.instance.isWeb ? null : PluginCallAudio(),
    callVideo: AnyPlatform.instance.isWeb ? null : PluginCallVideo(),
  );
  ref.onDispose(sync.dispose);
  sync.start();
  // The names come later, so Tox doesn't wait for them. The accounts change
  // as profiles come and go.
  final (host, os) = (
    ref.read(deviceNameProvider.future),
    ref.read(systemNameProvider.future),
  );
  (String, String)? names;
  List<HeldAccount>? accounts;
  void describe() {
    if ((names, accounts) case ((final host, final os), final accounts?)) {
      sync.describedAs = AccountDeviceInfo(
        app: 'bTox',
        host: host,
        os: os,
        accounts: accounts,
      );
    }
  }

  ref.listen(heldAccountsProvider, (_, next) {
    if (next case AsyncData(:final value)) {
      accounts = value;
      describe();
    }
  }, fireImmediately: true);
  _logger.unawaited('describe this device', () async {
    names = (await host, await os);
    describe();
  }());
  runTox(
    ref,
    tox,
    ref.watch(networkSettingsProvider(secretKey))!,
    sync.handleEvent,
  );
  return sync;
}

/// Outgoing friend message split into parts accepted by Tox.
final class _Outgoing {
  final FriendNumber friendNumber;
  final MessageType kind;
  final List<Uint8List> parts;
  // Count of leading delivered parts (Tox delivers in order).
  int delivered;
  // Tox message IDs for queued parts following the delivered count.
  final pending = <FriendMessageId>[];

  _Outgoing(this.friendNumber, this.kind, this.parts, {this.delivered = 0});

  int get next => delivered + pending.length;
}

/// Sync Tox state with events for a profile. When this device is the home for
/// the account, Tox callbacks become events and UI requests become events and
/// Tox calls. Because Tox starts without friends, we re-add every friend on
/// startup.
final class ToxSync {
  final Database _db;
  final Tox _tox;
  final Id<Profiles> _profileId;
  final int _maxMessageLength;
  final Duration _retryDelay;
  // Timeout for clearing typing indicators (Tox itself does not expire them).
  final Duration _typingFor;
  final MessageNotifier? _notifier;

  final _subscriptions = <StreamSubscription<Object?>>[];
  final _connectionChanges = StreamController<toxcore.Connection>.broadcast();
  final _homeChanges = StreamController<HomeSession?>.broadcast();
  HomeSession? _homeSession;
  var _disposed = false;

  Profile? _profile;
  Home? _home;
  ToxGroups? _groups;

  final _friendNumbers = <PublicKey, FriendNumber>{};
  // Friend request used when adding each friend to Tox (if any).
  final _requests = <PublicKey, (ToxAddress, String?)?>{};
  // Friend requests received since startup.
  final _toldRequests = <PublicKey, String>{};
  final _onlineFriends = <FriendNumber>{};
  final _typingTo = <FriendNumber, Timer>{};

  /// Outgoing messages in flight keyed by their Send event.
  final _outgoing = <EventId, _Outgoing>{};
  // Number of delivered message parts recorded before the last restart.
  var _deliveredBefore = <EventId, int>{};
  // Retry sending messages rejected by Tox unless something else sends first.
  Timer? _retry;

  var _transfers = const <Transfer>[];

  late final FileTransfers _files;
  final AvatarFiles _avatars;
  late final SyncSessions _syncSessions;

  // Populated when calls are supported; _calls is created once the account
  // starts.
  final CallAudio? _callAudio;
  final CallVideo? _callVideo;
  Calls? _calls;

  ToxSync(
    this._db,
    this._tox,
    this._profileId, {
    required int maxMessageLength,
    Duration retryDelay = const Duration(seconds: 1),
    Duration typingFor = const Duration(seconds: 3),
    MessageNotifier? notifier,
    Future<String> Function()? attachmentsDirectory,
    CallAudio? callAudio,
    CallVideo? callVideo,
  }) : _maxMessageLength = maxMessageLength,
       _callAudio = callAudio,
       _callVideo = callVideo,
       _retryDelay = retryDelay,
       _typingFor = typingFor,
       _notifier = notifier,
       _avatars = AvatarFiles(_db, _tox, _profileId) {
    _syncSessions = SyncSessions(
      _db,
      _tox,
      _avatars,
      _profileId,
      directory: attachmentsDirectory,
      notify: notifier?.notify,
      read: notifier?.read,
      invited: notifier == null
          ? null
          : (id, invite, from, account) =>
                notifier.invited(_profileId, id, invite, from, account),
      uninvited: notifier?.uninvited,
    );
    _files = FileTransfers(
      _db,
      _tox,
      _profileId,
      attachmentsDirectory ?? () async => '',
      (graph, content) => isIncoming(content)
          ? _recordIncoming(graph, content)
          : _home!.record(graph, content),
    );
  }

  toxcore.Connection get connection => _tox.selfGetConnectionStatus();

  Stream<toxcore.Connection> get connectionChanges => _connectionChanges.stream;

  /// The session with the home. Null if this account isn't linked.
  HomeSession? get homeSession => _homeSession;

  /// Self-description of this device for the other devices of the account.
  set describedAs(AccountDeviceInfo info) {
    if (!_disposed) {
      _syncSessions.describedAs = info;
    }
  }

  Stream<HomeSession?> get homeChanges => _homeChanges.stream;

  void start() {
    _logger.unawaited('forget live facts', _db.clearLiveFacts(_profileId));
    _subscriptions
      ..add(_db.watchProfile(_profileId).listen(_updateProfile))
      ..add(
        _db.watchAppSettings().listen((settings) {
          _files.autoAcceptSize = settings.autoAcceptFileSize;
          _syncSessions
            ..autoAcceptSize = settings.autoAcceptFileSize
            ..wakeAt = switch (settings) {
              AppSetting(
                whileClosed: WhileClosed.wake,
                :final pushUrl?,
                :final pushKey?,
                :final pushAuth?,
              ) =>
                AccountPushEndpoint(url: pushUrl, key: pushKey, auth: pushAuth),
              _ => null,
            };
        }),
      );
  }

  void dispose() {
    _disposed = true;
    _calls?.dispose();
    if (_calls != null) {
      CallHost.instance.remove(_profileId);
    }
    _retry?.cancel();
    ChatHost.instance.remove(_profileId);
    for (final timer in _typingTo.values) {
      timer.cancel();
    }
    for (final subscription in _subscriptions) {
      subscription.cancel();
    }
    _subscriptions.clear();
    _files.dispose();
    _syncSessions.dispose();
    _connectionChanges.close();
    _homeChanges.close();
    _logger.unawaited('forget live facts', _db.clearLiveFacts(_profileId));
  }

  void handleEvent(Event event) {
    _handle(event);
    _followHome();
  }

  void _followHome() {
    final connection = _syncSessions.homeConnection?.tox;
    final session = connection == null
        ? null
        : (connection: connection, caughtUp: _syncSessions.caughtUp);
    if (session != _homeSession) {
      _homeSession = session;
      _homeChanges.add(session);
      if (_syncSessions.caughtUp) {
        _syncSessions.describe();
      }
    }
  }

  void _handle(Event event) {
    switch (event) {
      case ToxEventSelfConnectionStatus(:final connectionStatus):
        _connectionChanges.add(connectionStatus);
      case ToxEventFriendConnectionStatus(
        :final friendNumber,
        :final connectionStatus,
      ):
        final online = connectionStatus != toxcore.Connection.none;
        final publicKey = _publicKeyOf(friendNumber);
        // Friend states for linked accounts are provided by the home device.
        if (publicKey != null && _home != null) {
          _logger.unawaited(
            'update online state',
            _db.updateLiveFacts(_profileId, [
              (
                Subject.friend(publicKey),
                FactValue.connection(connectionStatus.fact),
              ),
            ]),
          );
        }
        // Toxcore also notifies on transport changes (e.g. UDP to TCP) when the
        // friend was already online.
        if (online == _onlineFriends.contains(friendNumber)) {
          break;
        }
        if (!online) {
          _onlineFriends.remove(friendNumber);
          _files.friendOffline(friendNumber);
          _avatars.friendOffline(friendNumber);
          if (publicKey != null) {
            _calls?.friendOffline(publicKey);
          }
          _syncSessions.offline(friendNumber);
          _typingTo.remove(friendNumber)?.cancel();
          if (publicKey != null && _home != null) {
            _friendTyping([publicKey], typing: false);
          }
          // Tox drops messages that have not been delivered yet.
          for (final message in _outgoing.values) {
            if (message.friendNumber == friendNumber) {
              message.pending.clear();
            }
          }
        } else {
          _onlineFriends.add(friendNumber);
          if (publicKey != null) {
            _syncSessions.online(friendNumber, publicKey);
            _accepted(publicKey);
          }
          _sendMessages();
          if (_home != null) {
            _logger.unawaited('send our avatar', _sendAvatar(friendNumber));
          }
        }
      case ToxEventFriendLosslessPacket(:final friendNumber, :final data)
          when data.isNotEmpty && data[0] == syncPacketId:
        if (_publicKeyOf(friendNumber) case final publicKey?) {
          _syncSessions.received(friendNumber, publicKey, data);
        }
      case ToxEventFriendReadReceipt(:final friendNumber, :final messageId):
        for (final MapEntry(key: id, value: message) in _outgoing.entries) {
          if (message.friendNumber == friendNumber &&
              message.pending.remove(messageId)) {
            if (++message.delivered == message.parts.length) {
              _delivered(id);
            } else {
              _logger.unawaited(
                'keep how much of a message arrived',
                _db.setDeliveredParts(_profileId, id, message.delivered),
              );
            }
            break;
          }
        }
      case ToxEventFriendMessage(
        :final friendNumber,
        :final type,
        :final message,
      ):
        _receive(friendNumber, type, message);
      case ToxEventFriendName(:final friendNumber, :final name):
        if (_publicKeyOf(friendNumber) case final pk?) {
          _home?.named(pk, utf8.decode(name, allowMalformed: true));
        }
      case ToxEventFriendStatusMessage(:final friendNumber, :final message):
        if (_publicKeyOf(friendNumber) case final pk?) {
          _home?.fact(
            Subject.friend(pk),
            FactValue.statusMessage(utf8.decode(message, allowMalformed: true)),
          );
        }
      case ToxEventFriendStatus(:final friendNumber, :final status):
        if (_publicKeyOf(friendNumber) case final pk? when _home != null) {
          _logger.unawaited(
            'update away state',
            _db.updateLiveFacts(_profileId, [
              (Subject.friend(pk), FactValue.status(status.fact)),
            ]),
          );
        }
      case ToxEventFriendTyping(:final friendNumber, :final typing):
        if (_publicKeyOf(friendNumber) case final pk? when _typingShown) {
          _friendTyping([pk], typing: typing);
        }
      case ToxEventFriendRequest(:final publicKey, :final message):
        _logger.i('Received friend request from ${publicKey.toJson()}');
        if (_home case final home?) {
          final text = utf8.decode(message, allowMalformed: true);
          if (home.declined(publicKey, text)) {
            break;
          }
          final known = home.state.friends[publicKey];
          // Ignore duplicate friend requests resent by clients.
          if (known?.request == text || _toldRequests[publicKey] == text) {
            break;
          }
          _toldRequests[publicKey] = text;
          home.record(
            home.account,
            FriendRequested(pk: publicKey, message: text),
          );
          if (known?.wanted != true) {
            _notifier?.request?.call(
              _profileId,
              publicKey,
              text,
              _profile?.settings.nickname,
            );
          }
        }
      case ToxEventFileRecv(
        :final friendNumber,
        :final fileNumber,
        :final kind,
        :final fileSize,
        :final filename,
      ):
        final home = _home;
        if (home == null) {
          // Linked accounts receive files from the home device.
          if (_syncSessions.files case final files?) {
            files.offered(friendNumber, fileNumber, kind, fileSize);
          } else {
            _files.decline(friendNumber, fileNumber);
          }
        } else if (_publicKeyOf(friendNumber) case final pk?
            when kind == FileKind.avatar) {
          _logger.unawaited(
            'receive an avatar',
            _avatarOffered(home, pk, friendNumber, fileNumber, fileSize),
          );
        } else if (_publicKeyOf(friendNumber) case final pk?) {
          _logger.unawaited(
            'receive file',
            _files.offered(
              home.chatWith(pk),
              home.state.friends[pk]?.name ?? '',
              friendNumber,
              fileNumber,
              kind,
              fileSize,
              utf8.decode(filename, allowMalformed: true),
            ),
          );
        }
      case final ToxEventFileRecvChunk e:
        _filesOf(
          e.friendNumber,
          e.fileNumber,
        ).chunk(e.friendNumber, e.fileNumber, e.position, e.data);
      case final ToxEventFileChunkRequest e:
        _filesOf(
          e.friendNumber,
          e.fileNumber,
        ).requested(e.friendNumber, e.fileNumber, e.position, e.length);
      case final ToxEventFileRecvControl e:
        _filesOf(
          e.friendNumber,
          e.fileNumber,
        ).controlled(e.friendNumber, e.fileNumber, e.control);
      default:
        _groups?.handleEvent(event);
    }
  }

  // Linked accounts transfer files through the home device.
  ToxFiles get _toxFiles => _syncSessions.files ?? _files;

  ToxFiles _filesOf(FriendNumber friendNumber, FileNumber fileNumber) =>
      _avatars.moves(friendNumber, fileNumber) ? _avatars : _toxFiles;

  /// Handle an offered avatar; the file ID is the blob ID. An empty file means
  /// no avatar.
  Future<void> _avatarOffered(
    Home home,
    PublicKey pk,
    FriendNumber friendNumber,
    FileNumber fileNumber,
    int size,
  ) async {
    if (size == 0 || size > maxAvatarSize) {
      _avatars.decline(friendNumber, fileNumber);
      if (size == 0) {
        await home.avatarOf(pk, null);
      }
      return;
    }
    final blob = BlobId(_tox.fileGetFileId(friendNumber, fileNumber).bytes);
    if (await _db.getAvatar(_profileId, blob) != null) {
      _avatars.decline(friendNumber, fileNumber);
      await home.avatarOf(pk, blob);
      return;
    }
    _avatars.receive(
      friendNumber,
      fileNumber,
      blob,
      size,
      () => home.avatarOf(pk, blob),
    );
  }

  /// Send the account avatar (or an empty file if unset).
  Future<void> _sendAvatar(FriendNumber friendNumber) async {
    final blob = _profile?.settings.avatar;
    final bytes = blob == null
        ? Uint8List(0)
        : await _db.getAvatar(_profileId, blob);
    if (bytes != null && _onlineFriends.contains(friendNumber)) {
      _avatars.send(friendNumber, blob, bytes);
    }
  }

  PublicKey? _publicKeyOf(FriendNumber friendNumber) => _friendNumbers.entries
      .where((entry) => entry.value == friendNumber)
      .firstOrNull
      ?.key;

  void _receive(
    FriendNumber friendNumber,
    MessageType type,
    Uint8List message,
  ) {
    final home = _home;
    final pk = _publicKeyOf(friendNumber);
    final friend = home?.state.friends[pk];
    if (home == null || pk == null || friend == null || !friend.wanted) {
      _logger.w('Received a message from unknown friend $friendNumber');
      return;
    }
    _logger.unawaited(
      'save a message',
      _recordIncoming(
        home.chatWith(pk),
        Received(sender: friend.name ?? '', message: message, kind: type),
      ),
    );
  }

  /// Record an incoming sync event and show a notification if needed.
  Future<NewEvent?> _recordIncoming(
    GraphId chat,
    EventContent content, {
    String? title,
    String? sender,
  }) async {
    final home = _home!;
    final recorded = await home.record(chat, content);
    if (recorded case (_, final event, _)) {
      final listed = notifying(
        [
          (
            sender: sender,
            text: notificationText(content, chat, _texts),
            time: DateTime.fromMillisecondsSinceEpoch(event.time),
          ),
        ],
        home.state.setting<Mute>(Scope.conversation(chat)),
        clock.now(),
        [_nickname],
      );
      if (listed.isNotEmpty) {
        _notifier?.notify(
          ChatRef(_profileId, chat),
          title ?? home.state.friends[home.friendOf(chat)]?.name,
          listed,
          _profile?.settings.nickname,
        );
      }
    }
    return recorded;
  }

  void _updateProfile(Profile profile) {
    final first = _profile == null;
    final settings = profile.settings;
    final avatarChanged =
        !first && settings.avatar != _profile?.settings.avatar;
    try {
      if (settings.nickname != _profile?.settings.nickname) {
        _tox.selfSetName(utf8.encode(settings.nickname));
      }
      if (settings.statusMessage != _profile?.settings.statusMessage) {
        _tox.selfSetStatusMessage(utf8.encode(settings.statusMessage));
      }
    } on ApiException catch (e) {
      _logger.e('Failed to set profile info: $e');
    }
    _profile = profile;
    _syncSessions
      ..texts = _texts
      ..link(profile.publicKey, profile.home?.publicKey);
    _followHome();
    if (!first) {
      _home?.profileChanged(settings);
      if (!settings.typingIndicators) {
        _stopTyping();
      }
      if (avatarChanged && _home != null) {
        for (final friendNumber in _onlineFriends) {
          _logger.unawaited('send our avatar', _sendAvatar(friendNumber));
        }
      }
      return;
    }
    if (profile.home case final home?) {
      _subscriptions
        ..add(_db.watchIntents(_profileId).listen(_syncSessions.intentsChanged))
        ..add(_db.watchReads(_profileId).listen(_syncSessions.readsChanged))
        ..add(
          _db.watchTransfers(_profileId).listen(_syncSessions.transfersChanged),
        );
      ChatHost.instance.add(_profileId, earlier: _syncSessions.wantEarlier);
      _addFriend(
        home.publicKey,
        profile.pairingMessage == null ? null : home,
        profile.pairingMessage,
      );
      _startRelayedCalls(home.publicKey);
    } else {
      _logger.unawaited('load the account', _startHome(profile));
    }
  }

  bool get _typingShown =>
      _home != null && (_profile?.settings.typingIndicators ?? false);

  void _userTyping(GraphId chat, {required bool typing}) {
    final friend = _home?.friendOf(chat);
    final friendNumber = friend == null ? null : _friendNumbers[friend];
    if (friendNumber == null || !_typingShown) {
      return;
    }
    _typingTo.remove(friendNumber)?.cancel();
    if (typing) {
      _typingTo[friendNumber] = Timer(_typingFor, () {
        _typingTo.remove(friendNumber);
        _tellTyping(friendNumber, typing: false);
      });
    }
    _tellTyping(friendNumber, typing: typing);
  }

  void _tellTyping(FriendNumber friendNumber, {required bool typing}) {
    try {
      _tox.selfSetTyping(friendNumber, typing);
    } on ApiException catch (e) {
      _logger.w('Failed to tell friend $friendNumber of typing: $e');
    }
  }

  void _friendTyping(Iterable<PublicKey> friends, {required bool typing}) =>
      _logger.unawaited(
        'update typing',
        _db.updateLiveFacts(_profileId, [
          for (final pk in friends)
            (Subject.friend(pk), FactValue.typing(typing)),
        ]),
      );

  void _stopTyping() {
    for (final MapEntry(key: friendNumber, value: timer) in [
      ..._typingTo.entries,
    ]) {
      timer.cancel();
      _tellTyping(friendNumber, typing: false);
    }
    _typingTo.clear();
    _friendTyping(_friendNumbers.keys, typing: false);
  }

  /// Start relayed calls; the home device connects and records them.
  void _startRelayedCalls(PublicKey account) {
    final audio = _callAudio;
    if (audio == null) {
      return;
    }
    final relay = RelayProtocol(
      _tox.startAv(),
      homeNumber: () => _syncSessions.homeFriend,
      toHome: _syncSessions.toHome,
    );
    _syncSessions.onLiveFacts = relay.facts;
    final calls = _calls = Calls(
      _profileId,
      account,
      relay,
      audio,
      video: _callVideo,
      notifier: _notifier?.calls,
      chatOf: (friend) => GraphId.friend(account, friend),
      nameOf: _syncSessions.friendName,
      selfName: () => _syncSessions.accountName,
      record: (_, _) async => null,
      changed: (call) => CallHost.instance.changed(_profileId, call),
      busyElsewhere: () => CallHost.instance.busyElsewhere(_profileId),
      showVideo: CallHost.instance.showVideo,
    );
    CallHost.instance.add(_profileId, calls);
  }

  Future<void> _startHome(Profile profile) async {
    final home = await Home.load(_db, profile);
    _deliveredBefore = await _db.getDeliveredParts(_profileId);
    if (_disposed) {
      return;
    }
    _home = home;
    ChatHost.instance.add(_profileId, typing: _userTyping);
    await home.endInterrupted(stopped: () => _disposed);
    if (_disposed) {
      return;
    }
    _notifier?.calls?.stopRinging(_profileId);
    await home.profileChanged(profile.settings);
    if (_disposed) {
      return;
    }
    _updateFriends();
    final groups = _groups = ToxGroups(
      _tox,
      _db,
      _profileId,
      home,
      (pk) => _friendNumbers[pk],
      _publicKeyOf,
      () => _nickname,
      (chat, content, {title, sender}) => _logger.unawaited(
        'save a group message',
        _recordIncoming(chat, content, title: title, sender: sender),
      ),
    );
    await groups.load();
    if (_disposed) {
      return;
    }
    if (_callAudio case final audio?) {
      final calls = _calls = Calls(
        _profileId,
        home.me,
        ToxavProtocol(_tox.startAv(), (pk) => _friendNumbers[pk], _publicKeyOf),
        audio,
        video: _callVideo,
        notifier: _notifier?.calls,
        chatOf: home.chatWith,
        nameOf: (pk) => home.state.friends[pk]?.name,
        selfName: () => _nickname,
        record: home.record,
        changed: (call) => CallHost.instance.changed(_profileId, call),
        busyElsewhere: () => CallHost.instance.busyElsewhere(_profileId),
        showVideo: CallHost.instance.showVideo,
      );
      CallHost.instance.add(_profileId, calls);
    }
    _subscriptions
      ..add(_db.watchIntents(_profileId).listen(_intents))
      ..add(_db.watchTransfers(_profileId).listen(_transfersChanged));
  }

  void _intents(List<StoredIntent> intents) => _logger.unawaited(
    'write intents',
    _home!.intents(intents, _nickname).then((written) async {
      final (files, events) = written;
      for (final file in files) {
        _logger.unawaited('delete $file', deleteAttachment(file));
      }
      await _groups?.written(events);
      for (final (_, event, _) in events) {
        if (event.content
            case WantFriend(:final pk) || UnwantFriend(:final pk)) {
          // Clear the notified flag after handling the request so future
          // requests from this peer will notify again.
          _toldRequests.remove(pk);
          _notifier?.unrequested(pk);
        }
      }
      _updateFriends();
      _sendMessages();
    }),
  );

  void _transfersChanged(List<Transfer> transfers) {
    _transfers = transfers;
    _files.transfersChanged(transfers);
    _logger.unawaited(
      'start files',
      _home!.startFiles(transfers, _nickname).then((_) => _sendMessages()),
    );
  }

  String get _nickname => _profile?.settings.nickname ?? '';

  MessageTexts get _texts =>
      MessageTexts.hiding(_profile?.settings.hiddenAfterZero ?? const []);

  /// Sync the Tox friend list with the account.
  void _updateFriends() {
    final friends = _home!.state.friends;
    // Process friend requests first so re-adding a contact sends a new request.
    for (final requested in [true, false]) {
      for (final MapEntry(key: pk, value: friend) in friends.entries) {
        if (friend.wanted && (friend.nospam != null) == requested) {
          _addFriend(pk, switch (friend.nospam) {
            final nospam? => ToxAddress.of(pk, nospam),
            null => null,
          }, friend.requestMessage);
        }
      }
    }
    for (final pk in [..._friendNumbers.keys]) {
      if (friends[pk]?.wanted != true) {
        _deleteFriend(pk);
      }
    }
    _sendMessages();
  }

  /// Add [pk] to Tox, sending a friend request to [address] if provided. If the
  /// friend is already added (e.g. they deleted us), re-add them to send a new
  /// request.
  void _addFriend(PublicKey pk, ToxAddress? address, [String? message]) {
    final request = address == null ? null : (address, message);
    if (_friendNumbers.containsKey(pk)) {
      if (request == null || request == _requests[pk]) {
        return;
      }
      _deleteFriend(pk);
    }
    try {
      _friendNumbers[pk] = address == null
          ? _tox.friendAddNorequest(pk)
          : _tox.friendAdd(address, utf8.encode(message ?? ''));
      _requests[pk] = request;
    } on ApiException catch (e) {
      _logger.e('Failed to add friend ${pk.toJson()}: $e');
    }
  }

  void _deleteFriend(PublicKey publicKey) {
    final friendNumber = _friendNumbers.remove(publicKey)!;
    _requests.remove(publicKey);
    _onlineFriends.remove(friendNumber);
    _calls?.friendOffline(publicKey);
    _syncSessions.offline(friendNumber);
    _outgoing.removeWhere((_, message) => message.friendNumber == friendNumber);
    _files.friendOffline(friendNumber);
    try {
      _tox.friendDelete(friendNumber);
    } on ApiException catch (e) {
      _logger.e('Failed to delete friend $friendNumber: $e');
    }
  }

  /// Handle a friend first connecting online (confirming they accepted our
  /// request).
  void _accepted(PublicKey pk) {
    if (_profile?.home?.publicKey == pk) {
      if (_profile?.pairingMessage != null) {
        _logger.unawaited(
          'clear the pairing request',
          _db.clearPairingMessage(_profileId),
        );
      }
      return;
    }
    if (_requests.containsKey(pk)) {
      _requests[pk] = null;
    }
    _home?.accepted(pk);
  }

  void _delivered(EventId id) {
    final message = _outgoing.remove(id);
    _home?.delivered(id);
    _deliveredBefore.remove(id);
    if (message != null && message.parts.length > 1) {
      _logger.unawaited(
        'forget how much of a message arrived',
        _db.forgetDeliveredParts(_profileId, id),
      );
    }
  }

  void _sendMessages() {
    _retry?.cancel();
    _retry = null;
    final home = _home;
    if (home == null) {
      return;
    }
    for (final MapEntry(key: id, value: pk) in home.undelivered.entries) {
      final friendNumber = _friendNumbers[pk];
      if (friendNumber == null || !_onlineFriends.contains(friendNumber)) {
        continue;
      }
      if (home.store[id]?.content case Send(:final message, :final kind)) {
        _send(
          id,
          _outgoing[id] ??= _Outgoing(
            friendNumber,
            kind,
            splitMessage(message, _maxMessageLength),
            delivered: _deliveredBefore[id] ?? 0,
          ),
        );
      }
    }
    for (final transfer in _transfers) {
      if (home.friendOf(transfer.graph) case final pk?) {
        if (_friendNumbers[pk] case final friendNumber?
            when _onlineFriends.contains(friendNumber)) {
          _files.send(transfer, friendNumber);
        }
      }
    }
  }

  /// Send the remaining parts of [message] to Tox starting after the last
  /// accepted part.
  void _send(EventId id, _Outgoing message) {
    if (message.next == message.parts.length) {
      return;
    }
    try {
      while (message.next < message.parts.length) {
        message.pending.add(
          _tox.friendSendMessage(
            message.friendNumber,
            message.kind,
            message.parts[message.next],
          ),
        );
      }
    } on ApiException catch (e) {
      _logger.w('Failed to send message $id: $e');
      _retry ??= Timer(_retryDelay, _sendMessages);
      return;
    }
    _home!.sent(id);
  }
}
