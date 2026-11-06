import 'dart:typed_data';

import 'package:btox/models/crypto.dart';
import 'package:btox/sync/event.dart';
import 'package:btox/sync/fact.dart';
import 'package:btox/sync/setting.dart';
import 'package:btox/sync/store.dart';
import 'package:freezed_annotation/freezed_annotation.dart';

part 'account.freezed.dart';

@freezed
abstract class AccountFriend with _$AccountFriend {
  const factory AccountFriend({
    @Default(false) bool wanted,
    String? name,
    String? statusMessage,
    // A friend request waiting for an answer.
    String? request,
    // The nospam for our outgoing friend request until accepted.
    ToxAddressNospam? nospam,
    String? requestMessage,
  }) = _AccountFriend;
}

@freezed
abstract class AccountChat with _$AccountChat {
  const factory AccountChat({
    String? name,
    @Default(false) bool joined,
    String? selfName,
  }) = _AccountChat;
}

/// The state of a chat invite based on the latest answer and the home device
/// result.
enum InviteStatus { pending, joining, joined, failed, declined }

@freezed
abstract class AccountInvite with _$AccountInvite {
  const factory AccountInvite({
    required PublicKey from,
    required ChatKind kind,
    required String name,
    @Default(InviteStatus.pending) InviteStatus status,
    // The chat joined from this invite (even if it later rejected the account).
    ChatId? chat,
    // Failed for a missing or wrong password.
    @Default(false) bool needsPassword,
  }) = _AccountInvite;
}

/// A chat merged with [into], linked by the relay bot keys in each chat.
@freezed
abstract class AccountMerge with _$AccountMerge {
  const factory AccountMerge({
    required PublicKey bot,
    required ChatId into,
    required PublicKey intoBot,
  }) = _AccountMerge;
}

/// A device's Web Push [url], with the P-256 [key] and [auth] secret to encrypt
/// messages for.
@freezed
abstract class AccountPushEndpoint with _$AccountPushEndpoint {
  const factory AccountPushEndpoint({
    required String url,
    required Uint8List key,
    required Uint8List auth,
    @Default(false) bool preview,
  }) = _AccountPushEndpoint;
}

/// Self-description of a device: the client [app], the [host] (device name of
/// a phone, host name of a computer), the [os] and the [accounts] the client
/// holds.
@freezed
abstract class AccountDeviceInfo with _$AccountDeviceInfo {
  const factory AccountDeviceInfo({
    required String app,
    required String host,
    required String os,
    required List<HeldAccount> accounts,
  }) = _AccountDeviceInfo;
}

@freezed
abstract class AccountState with _$AccountState {
  const factory AccountState({
    String? name,
    String? statusMessage,
    @Default({}) Map<PublicKey, AccountFriend> friends,
    @Default({}) Map<ChatId, AccountChat> chats,
    @Default({}) Map<ChatId, AccountMerge> merges,
    // Map of chat IDs to the bot relaying messages from another chat.
    @Default({}) Map<ChatId, PublicKey> relayBots,
    // Per conversation, the rank and ID of the last event read.
    @Default({}) Map<GraphId, (int, EventId)> read,
    // Settings keyed by scope and setting kind.
    @Default({}) Map<Scope, Map<int, Kept<Setting>>> settings,
    @Default({}) Map<EventId, AccountInvite> invites,
    // Map of linked device public keys to display names.
    @Default({}) Map<PublicKey, String> devices,
    // The push endpoint of each device that asked to be woken.
    @Default({}) Map<PublicKey, AccountPushEndpoint> pushEndpoints,
    // Device descriptions by device key.
    @Default({}) Map<PublicKey, AccountDeviceInfo> deviceInfos,
    // Map from [NewChat] and [JoinChat] event IDs to the created or joined
    // chat (or null if Tox refused).
    @Default({}) Map<EventId, ChatId?> chatsJoined,
    // All stored facts (some are also exposed in the fields above).
    required Facts facts,
  }) = _AccountState;

  const AccountState._();

  T? setting<T extends Setting>(Scope scope) => settings[scope]?.values
      .map((kept) => kept.value)
      .whereType<T>()
      .firstOrNull;

  /// Build the account state from [events] in rank order (last writer wins).
  factory AccountState.of(Iterable<(EventId, SyncEvent)> events) =>
      AccountFold().update([...events]);
}

/// Incrementally builds the account state like [AccountState.of] as events
/// arrive. New events ranked after the last applied event are applied directly;
/// anything else rebuilds the state from scratch.
final class AccountFold {
  var _facts = Facts();
  final _friends = <PublicKey, AccountFriend>{};
  final _merges = <ChatId, AccountMerge>{};
  final _relayBots = <ChatId, PublicKey>{};
  final _settings = <Scope, Map<int, Kept<Setting>>>{};
  final _read = <GraphId, (int, EventId)>{};
  final _invites = <EventId, AccountInvite>{};
  final _devices = <PublicKey, String>{};
  final _pushEndpoints = <PublicKey, AccountPushEndpoint>{};
  final _deviceInfos = <PublicKey, AccountDeviceInfo>{};
  final _chatsJoined = <EventId, ChatId?>{};
  // The last event added, in rank order.
  (int, EventId)? _last;
  var _events = const <(EventId, SyncEvent)>[];
  AccountState? _state;

  /// Return the state for [events]. It may extend the previous list or replace
  /// it.
  AccountState update(List<(EventId, SyncEvent)> events) {
    final grown =
        events.length >= _events.length &&
        (_events.isEmpty || events[_events.length - 1].$1 == _events.last.$1);
    if (!grown || !_addAll(events.skip(_events.length))) {
      _facts = Facts();
      for (final map in [
        _friends,
        _merges,
        _relayBots,
        _settings,
        _read,
        _invites,
        _devices,
        _pushEndpoints,
        _deviceInfos,
        _chatsJoined,
      ]) {
        map.clear();
      }
      _last = null;
      _state = null;
      _addAll(events);
    }
    _events = events;
    return _state ??= _build();
  }

  /// Apply [added] in rank order; return false if an event does not follow the
  /// last.
  bool _addAll(Iterable<(EventId, SyncEvent)> added) {
    for (final (id, event) in rankOrder(added)) {
      if (!isAfter((event.rank, id), _last)) {
        return false;
      }
      _last = (event.rank, id);
      _state = null;
      _add(id, event);
    }
    return true;
  }

  AccountFriend _friend(PublicKey pk) => _friends[pk] ?? const AccountFriend();

  void _add(EventId id, SyncEvent event) {
    switch (event.content) {
      case FactContent(:final subject, :final value):
        _facts.set(subject, value);
      case WantFriend(:final pk, :final requestMessage, :final nospam):
        _friends[pk] = _friend(pk).copyWith(
          wanted: true,
          request: null,
          nospam: nospam,
          requestMessage: requestMessage,
        );
      case UnwantFriend(:final pk):
        _friends[pk] = _friend(pk).copyWith(wanted: false, request: null);
      case FriendRequested(:final pk, :final message):
        _friends[pk] = _friend(pk).copyWith(request: message);
      case MergeChat(
        :final chat,
        :final bot,
        :final into,
        :final intoBot,
        :final merged,
      ):
        if (merged) {
          _merges[chat] = AccountMerge(bot: bot, into: into, intoBot: intoBot);
        } else {
          _merges.remove(chat);
        }
      case RelayBot(:final chat, :final bot, :final relays):
        if (relays) {
          _relayBots[chat] = bot;
        } else {
          _relayBots.remove(chat);
        }
      case SettingContent(:final scope, :final setting):
        (_settings[scope] ??= {})[setting.value.kind] = setting;
      case ClearSetting(:final scope, :final kind):
        if (_settings[scope] case final kinds?) {
          kinds.remove(kind);
          if (kinds.isEmpty) {
            _settings.remove(scope);
          }
        }
      case ReadUpTo(:final graph, :final event, :final rank):
        if (isAfter((rank, event), _read[graph])) {
          _read[graph] = (rank, event);
        }
      case ChatInvite(:final from, :final kind, :final name):
        _invites[id] = AccountInvite(from: from, kind: kind, name: name);
      case AnswerInvite(:final invite, :final join):
        if (_invites[invite] case final known?) {
          _invites[invite] = known.copyWith(
            status: join ? InviteStatus.joining : InviteStatus.declined,
          );
        }
      case InviteJoined(:final invite, :final chat, :final needsPassword):
        if (_invites[invite] case final known?) {
          _invites[invite] = known.copyWith(
            status: chat == null ? InviteStatus.failed : InviteStatus.joined,
            chat: chat ?? known.chat,
            needsPassword: needsPassword,
          );
        }
      case DeviceContent(:final pk, :final name):
        _devices[pk] = name;
      case DeviceGone(:final pk):
        _devices.remove(pk);
        _pushEndpoints.remove(pk);
        _deviceInfos.remove(pk);
      case PushEndpointContent(
        :final device,
        :final url,
        :final key,
        :final auth,
        :final preview,
      ):
        if (url.isEmpty) {
          _pushEndpoints.remove(device);
        } else {
          _pushEndpoints[device] = AccountPushEndpoint(
            url: url,
            key: key,
            auth: auth,
            preview: preview,
          );
        }
      case DeviceInfoContent(
        :final device,
        :final app,
        :final host,
        :final os,
        :final accounts,
      ):
        _deviceInfos[device] = AccountDeviceInfo(
          app: app,
          host: host,
          os: os,
          accounts: accounts,
        );
      case ChatJoined(:final intent, :final chat):
        _chatsJoined[intent] = chat;
      default:
        break;
    }
  }

  AccountState _build() {
    final facts = _facts.copy();
    String? statusMessageOf(Subject subject) =>
        facts.find(subject, (v) => v is StatusMessageValue ? v.message : null);
    final friends = {..._friends};
    for (final subject in facts.subjects) {
      if (subject case FriendSubject(:final pk)) {
        friends[pk] = (friends[pk] ?? const AccountFriend()).copyWith(
          name: facts.nameOf(subject),
          statusMessage: statusMessageOf(subject),
        );
      }
    }
    return AccountState(
      name: facts.nameOf(const Subject.account()),
      statusMessage: statusMessageOf(const Subject.account()),
      friends: friends,
      chats: {
        for (final subject in facts.subjects)
          if (subject case ChatSubject(:final chat))
            chat: AccountChat(
              name: facts.nameOf(subject),
              joined:
                  facts.find(
                    subject,
                    (v) => v is JoinedValue ? v.joined : null,
                  ) ??
                  false,
              selfName: facts.find(
                subject,
                (v) => v is SelfNameValue ? v.name : null,
              ),
            ),
      },
      merges: {..._merges},
      relayBots: {..._relayBots},
      read: {..._read},
      settings: {
        for (final MapEntry(:key, :value) in _settings.entries) key: {...value},
      },
      invites: {..._invites},
      devices: {..._devices},
      pushEndpoints: {..._pushEndpoints},
      deviceInfos: {..._deviceInfos},
      chatsJoined: {..._chatsJoined},
      facts: facts,
    );
  }
}

/// Whether [a] comes after [b] in last-writer-wins order: by rank, then ID.
bool isAfter((int, EventId) a, (int, EventId)? b) =>
    b == null || compareRanks(a, b) > 0;
