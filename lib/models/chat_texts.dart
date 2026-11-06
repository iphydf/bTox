import 'package:btox/l10n/generated/app_localizations.dart';
import 'package:btox/models/chat_view.dart';
import 'package:btox/models/crypto.dart';
import 'package:btox/sync/account.dart';
import 'package:btox/sync/event.dart';
import 'package:btox/sync/fact.dart';

/// Return the display name for a member in a chat. If they don't have a name
/// yet, fall back to the first 8 characters of their public key.
String memberName(AppLocalizations l10n, String? name, PublicKey? key) =>
    switch ((name, key)) {
      (final name?, _) when name.isNotEmpty => name,
      (_, final key?) => key.toJson().substring(0, 8),
      _ => l10n.defaultContactName,
    };

/// Return the display name for one of our profiles. A linked account has no
/// name until it has synced.
String profileName(AppLocalizations l10n, String? name) => switch (name) {
  null => l10n.linkedAccount,
  '' => l10n.me,
  final name => name,
};

/// Return whether a friend is online, away, or busy. Null for groups.
String? presenceText(AppLocalizations l10n, ChatSummary chat) =>
    switch ((chat.online, chat.status)) {
      (null, _) => null,
      (false, _) => l10n.offline,
      (true, UserStatus.away) => l10n.statusAway,
      (true, UserStatus.busy) => l10n.statusBusy,
      (true, _) => l10n.online,
    };

/// Return the text to show below the name of [chat], if any.
String? aboutText(AppLocalizations l10n, ChatSummary chat) => switch (chat) {
  ChatSummary(typing: true) => l10n.typing,
  ChatSummary(:final about) when about.isNotEmpty => about,
  _ => presenceText(l10n, chat),
};

/// Format a chat notice [entry] into a localised string.
String noticeText(AppLocalizations l10n, ChatEntry entry) {
  String named(String name, PublicKey? key) => memberName(l10n, name, key);
  return switch (entry.happened) {
    PeerJoined(:final peer, :final name) => l10n.memberJoined(
      named(name, peer),
    ),
    PeerLeft(:final peer, :final name) => l10n.memberLeft(named(name, peer)),
    PeerRenamed(:final peer, :final old, :final name) => l10n.memberRenamed(
      named(old, peer),
      named(name, peer),
    ),
    TopicSet(name: '', by: null, :final topic) => l10n.topicSetBySomeone(topic),
    TopicSet(:final by, :final name, :final topic) => l10n.topicSet(
      named(name, by),
      topic,
    ),
    TitleSet(name: '', by: null, :final title) => l10n.titleSetBySomeone(title),
    TitleSet(:final by, :final name, :final title) => l10n.titleSet(
      named(name, by),
      title,
    ),
    Moderated(name: '', by: null, :final peer, :final peerName, role: null) =>
      l10n.memberKickedBySomeone(named(peerName, peer)),
    Moderated(
      :final by,
      :final name,
      :final peer,
      :final peerName,
      role: null,
    ) =>
      l10n.memberKicked(named(name, by), named(peerName, peer)),
    Moderated(name: '', by: null, :final peer, :final peerName, :final role?) =>
      l10n.memberRoleBySomeone(named(peerName, peer), role.name),
    Moderated(
      :final by,
      :final name,
      :final peer,
      :final peerName,
      :final role?,
    ) =>
      l10n.memberRole(named(name, by), named(peerName, peer), role.name),
    _ => entry.content.plainText,
  };
}

/// Summarise a run of join and leave notices into a single line.
String comingsText(AppLocalizations l10n, List<ChatEntry> run) {
  // Deduplicate members by public key.
  final came = <PublicKey, String>{};
  final went = <PublicKey, String>{};
  for (final entry in run) {
    switch (entry.happened) {
      case PeerJoined(:final peer, :final name):
        came.putIfAbsent(peer, () => name);
      case PeerLeft(:final peer, :final name):
        went.putIfAbsent(peer, () => name);
      default:
        break;
    }
  }
  String names(Map<PublicKey, String> all) {
    final named = [
      for (final MapEntry(key: key, value: name) in all.entries)
        memberName(l10n, name, key),
    ];
    return switch (named) {
      [final a] => a,
      [final a, final b] => l10n.namesTwo(a, b),
      [final a, final b, final c] => l10n.namesThree(a, b, c),
      [final a, final b, ...final more] => l10n.namesMore(a, b, more.length),
      [] => '',
    };
  }

  String people(Map<PublicKey, String> who) =>
      who.length == 1 ? 'one' : 'other';
  return [
    if (came.isNotEmpty) l10n.membersJoined(names(came), people(came)),
    if (went.isNotEmpty) l10n.membersLeft(names(went), people(went)),
  ].join('; ');
}

/// The text for an invite to a chat from the friend named [from].
String inviteText(AppLocalizations l10n, AccountInvite invite, String? from) {
  final friend = from ?? l10n.defaultContactName;
  return switch (invite.kind) {
    ChatKind.group => l10n.groupInvite(friend, invite.name),
    ChatKind.conference => l10n.conferenceInvite(friend),
  };
}
