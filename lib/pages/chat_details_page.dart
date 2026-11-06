import 'dart:convert';

import 'package:btox/l10n/generated/app_localizations.dart';
import 'package:btox/logger.dart';
import 'package:btox/models/chat_details.dart';
import 'package:btox/models/chat_merge.dart';
import 'package:btox/models/chat_texts.dart';
import 'package:btox/models/chat_view.dart';
import 'package:btox/models/crypto.dart';
import 'package:btox/models/id.dart';
import 'package:btox/models/persistence.dart' show Profiles;
import 'package:btox/pages/merge_chat_page.dart';
import 'package:btox/providers/chats.dart';
import 'package:btox/providers/drafts.dart';
import 'package:btox/providers/profiles.dart';
import 'package:btox/sync/event.dart';
import 'package:btox/sync/fact.dart';
import 'package:btox/sync/setting.dart';
import 'package:btox/widgets/chat_avatar.dart';
import 'package:btox/widgets/circle_identicon.dart';
import 'package:btox/widgets/confirm_dialog.dart';
import 'package:btox/widgets/copy_text.dart';
import 'package:btox/widgets/database_write.dart';
import 'package:btox/widgets/dates.dart';
import 'package:btox/widgets/group_settings.dart';
import 'package:btox/widgets/load_failed.dart';
import 'package:btox/widgets/mute_chat.dart';
import 'package:btox/widgets/remove_chat.dart';
import 'package:btox/widgets/section_header.dart';
import 'package:btox/widgets/text_dialog.dart';
import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:toxcore/tox_constants.dart';

const _logger = Logger(['ChatDetailsPage']);

/// Maximum age of relayed names shown without expanding the list.
const _recentlySeen = Duration(days: 30);

/// Maximum number of members shown without expanding the list.
const _firstMembers = 5;

/// Show details for a friend or the members of a group or conference.
final class ChatDetailsPage extends ConsumerWidget {
  final ChatRef chat;

  const ChatDetailsPage({super.key, required this.chat});

  static Route<void> route(ChatRef chat) =>
      MaterialPageRoute(builder: (_) => ChatDetailsPage(chat: chat));

  @override
  Widget build(BuildContext context, WidgetRef ref) => Scaffold(
    appBar: AppBar(),
    body: switch (ref.watch(chatDetailsProvider(chat))) {
      AsyncData(value: final details) => _Details(details: details),
      AsyncError() => const LoadFailed(),
      _ => const Center(child: CircularProgressIndicator()),
    },
  );
}

final class _Details extends HookConsumerWidget {
  final ChatDetails details;

  const _Details({required this.details});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    final summary = details.summary;
    final allMembers = useState(false);
    return ListView(
      padding: const EdgeInsets.only(bottom: 16),
      children: [
        const SizedBox(height: 8),
        Center(child: ChatAvatar.of(summary, online: summary.online, size: 96)),
        const SizedBox(height: 16),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Text(
            summary.name ?? l10n.defaultContactName,
            textAlign: TextAlign.center,
            style: theme.textTheme.headlineSmall,
          ),
        ),
        if (presenceText(l10n, summary) ?? _kindText(l10n, details)
            case final text?)
          Text(
            text,
            textAlign: TextAlign.center,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        const SizedBox(height: 8),
        ...switch (summary) {
          ChatSummary(closed: true) => const [],
          ChatSummary(key: final PublicKey friend) => _friend(
            context,
            ref,
            friend,
          ),
          ChatSummary(chatId: final chat?) => _group(
            context,
            ref,
            chat,
            allMembers,
          ),
          _ => const [],
        },
      ],
    );
  }

  List<Widget> _friend(BuildContext context, WidgetRef ref, PublicKey friend) {
    final l10n = AppLocalizations.of(context)!;
    final summary = details.summary;
    final error = Theme.of(context).colorScheme.error;
    return [
      if (summary.about.isNotEmpty)
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
          child: Text(summary.about, textAlign: TextAlign.center),
        ),
      MuteTile(chat: summary),
      _HideAfterZero(chat: summary.ref),
      // We can only send files to friends in Tox.
      _PicturesAsQoi(chat: summary.ref),
      _Key(
        title: l10n.publicKey,
        value: friend.toJson(),
        copied: l10n.publicKeyCopied,
      ),
      const Divider(),
      ListTile(
        leading: Icon(Icons.delete_outline, color: error),
        title: Text(l10n.removeFriend, style: TextStyle(color: error)),
        onTap: () async {
          final navigator = Navigator.of(context);
          if (await removeFriend(context, ref, summary, friend)) {
            navigator.popUntil((route) => route.isFirst);
          }
        },
      ),
    ];
  }

  List<Widget> _group(
    BuildContext context,
    WidgetRef ref,
    ChatId chat,
    ValueNotifier<bool> allMembers,
  ) {
    final l10n = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    final summary = details.summary;
    final group = chat is GroupChat ? chat : null;
    final members = details.members;
    final merged =
        (ref.watch(chatMergeProvider(summary.ref))?.sides.length ?? 0) > 1;
    return [
      if (group != null && (summary.about.isNotEmpty || details.maySetTopic))
        _Topic(group: group, details: details),
      if (members == null)
        Padding(
          padding: const EdgeInsets.all(16),
          child: Text(
            l10n.membersWhileOnline,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        )
      else ...[
        SectionHeader(l10n.chatMembers(members.length + 1)),
        ListTile(
          leading: CircleIdenticon(bytes: details.selfKey),
          title: Text(details.selfName ?? l10n.defaultContactName),
          subtitle: _subtitle([l10n.you, _roleText(l10n, details.selfRole)]),
        ),
        for (final member
            in allMembers.value ? members : members.take(_firstMembers))
          _Member(details: details, member: member),
        if (!allMembers.value && members.length > _firstMembers)
          TextButton(
            onPressed: () => allMembers.value = true,
            child: Text(l10n.seeAll(members.length + 1)),
          ),
      ],
      _InviteFriends(chat: chat, profile: summary.ref.profile),
      MuteTile(chat: summary),
      _RelayBot(chat: chat, details: details, merged: merged),
      if (group != null) ...[
        if (details.selfRole == Role.founder)
          GroupSettings(group: group, details: details),
        // Private groups can't be joined by chat ID.
        if (details.privacy != Privacy.private)
          _Key(
            title: l10n.chatId,
            value: group.id.toJson(),
            copied: l10n.chatIdCopied,
          ),
      ],
      // Hide Leave on merged chats, because it would only leave one of
      // the underlying chats.
      if (!merged) ...[
        const Divider(),
        ListTile(
          leading: Icon(Icons.logout, color: theme.colorScheme.error),
          title: Text(
            l10n.leaveChat,
            style: TextStyle(color: theme.colorScheme.error),
          ),
          onTap: () async {
            final navigator = Navigator.of(context);
            if (await leaveChat(context, ref, summary)) {
              navigator.popUntil((route) => route.isFirst);
            }
          },
        ),
      ],
    ];
  }
}

String? _kindText(AppLocalizations l10n, ChatDetails details) =>
    switch ((details.summary.chatId, details.privacy)) {
      (ConferenceChat(), _) => l10n.conference,
      (_, Privacy.private) => l10n.privateGroup,
      (_, Privacy.public) => l10n.publicGroup,
      (_, null) => null,
    };

final class _Topic extends ConsumerWidget {
  final GroupChat group;
  final ChatDetails details;

  const _Topic({required this.group, required this.details});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    final topic = details.summary.about;
    return ListTile(
      leading: const Icon(Icons.topic_outlined),
      title: Text(l10n.groupTopic),
      subtitle: topic.isEmpty ? null : Text(topic),
      trailing: details.maySetTopic ? const Icon(Icons.edit_outlined) : null,
      onTap: !details.maySetTopic
          ? null
          : () async {
              final entered = await askText(
                context,
                title: l10n.groupTopic,
                initial: topic,
                multiline: true,
                validator: (text) =>
                    utf8.encode(text.trim()).length > toxGroupMaxTopicLength
                    ? l10n.topicTooLong
                    : null,
              );
              if (entered != null && context.mounted) {
                await wantFact(
                  context,
                  ref,
                  details.summary.ref.profile,
                  Subject.chat(group),
                  FactValue.topic(entered.trim()),
                );
              }
            },
    );
  }
}

/// List tile for another member of the chat.
final class _Member extends ConsumerWidget {
  final ChatDetails details;
  final ChatMember member;

  const _Member({required this.details, required this.member});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    final name = memberName(l10n, member.name, member.pk);
    return ListTile(
      leading: CircleIdenticon(bytes: member.pk),
      title: Text(name),
      subtitle: _subtitle([
        _roleText(l10n, member.role),
        _statusText(l10n, member.status),
      ]),
      // Conferences have no private messages and no roles.
      trailing: switch (details.summary.chatId) {
        final GroupChat group => PopupMenuButton<void>(
          itemBuilder: (_) => _menu(context, ref, group, name),
        ),
        _ => null,
      },
    );
  }

  List<PopupMenuEntry<void>> _menu(
    BuildContext context,
    WidgetRef ref,
    GroupChat group,
    String name,
  ) {
    final l10n = AppLocalizations.of(context)!;
    final chat = details.summary.ref;
    Future<void> want(FactValue value) => wantFact(
      context,
      ref,
      chat.profile,
      Subject.peer(group, member.pk),
      value,
    );
    return [
      PopupMenuItem(
        onTap: () {
          ref.read(chatDraftProvider(chat)).privately.value = member.pk;
          Navigator.pop(context);
        },
        child: Text(l10n.messagePrivately),
      ),
      for (final role in details.rolesFor(member))
        PopupMenuItem(
          onTap: () => want(FactValue.role(role)),
          child: Text(switch (role) {
            Role.moderator => l10n.makeModerator,
            Role.observer => l10n.makeObserver,
            Role.founder || Role.user => l10n.makeUser,
          }),
        ),
      if (details.mayRemove(member))
        PopupMenuItem(
          onTap: () async {
            if (await confirm(
                  context,
                  title: l10n.removeMember,
                  message: l10n.removeMemberMessage(name),
                  action: l10n.remove,
                ) &&
                context.mounted) {
              await want(const FactValue.present(false));
            }
          },
          child: Text(
            l10n.removeMember,
            style: TextStyle(color: Theme.of(context).colorScheme.error),
          ),
        ),
    ];
  }
}

/// Options for chats with a relay bot. We only show these if some messages look
/// relayed.
final class _RelayBot extends ConsumerWidget {
  final ChatId chat;
  final ChatDetails details;
  final bool merged;

  const _RelayBot({
    required this.chat,
    required this.details,
    required this.merged,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    final ChatDetails(:summary, :relayed) = details;
    final account = ref.watch(accountProvider(summary.ref.profile)).value;
    if (merged) {
      return ListTile(
        leading: const Icon(Icons.call_split),
        title: Text(l10n.unmergeChat),
        onTap: () => ref.write(
          context,
          (db) => db.showApart(
            summary.ref.profile,
            chat.graph,
            account?.merges ?? const {},
          ),
        ),
      );
    }
    final bot = account?.relayBots[chat];
    if (bot == null &&
        ref
            .watch(chatSendersProvider(summary.ref))
            .every((sender) => sender.relayed == 0)) {
      return const SizedBox.shrink();
    }
    return Column(
      children: [
        if (relayed != null) _SeenNames(relayed: relayed),
        if (bot == null)
          ListTile(
            leading: const Icon(Icons.smart_toy_outlined),
            title: Text(l10n.relayBotNames),
            onTap: () => Navigator.push(
              context,
              MaterialPageRoute<void>(
                builder: (_) => RelayBotPage(chat: summary),
              ),
            ),
          )
        else
          ListTile(
            leading: const Icon(Icons.person_off_outlined),
            title: Text(l10n.stopRelayBotNames),
            onTap: () {
              _logger.i('No more names from the relay bot in ${chat.graph}');
              ref.write(
                context,
                (db) => db.addIntent(
                  summary.ref.profile,
                  RelayBot(chat: chat, bot: bot, relays: false),
                ),
              );
            },
          ),
        ListTile(
          leading: const Icon(Icons.merge),
          title: Text(l10n.mergeChat),
          onTap: () => Navigator.push(
            context,
            MaterialPageRoute<void>(
              builder: (_) => MergeChatPage(chat: summary),
            ),
          ),
        ),
      ],
    );
  }
}

/// Names of people who have spoken through a relay bot (not current members).
final class _SeenNames extends HookWidget {
  final RelayedNames relayed;

  const _SeenNames({required this.relayed});

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    final all = useState(false);
    final since = clock.now().subtract(_recentlySeen);
    final shown = all.value
        ? relayed.seen
        : relayed.seen.where((s) => s.last.isAfter(since)).toList();
    return Column(
      children: [
        SectionHeader(l10n.seenThrough(relayed.name)),
        for (final seen in shown)
          ListTile(
            dense: true,
            visualDensity: VisualDensity.compact,
            title: Text(seen.name),
            trailing: Text(
              recentText(context, seen.last),
              style: theme.textTheme.bodySmall,
            ),
          ),
        if (shown.length < relayed.seen.length)
          TextButton(
            onPressed: () => all.value = true,
            child: Text(l10n.showMoreSeen(relayed.seen.length - shown.length)),
          ),
      ],
    );
  }
}

final class _PicturesAsQoi extends ConsumerWidget {
  final ChatRef chat;

  const _PicturesAsQoi({required this.chat});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    return SwitchListTile(
      secondary: const Icon(Icons.image_outlined),
      title: Text(l10n.sendPicturesAsQoi),
      subtitle: Text(l10n.sendPicturesAsQoiHint),
      value: ref.watch(pictureFormatProvider(chat)) == PictureEncoding.qoi,
      onChanged: (qoi) async {
        final scope = Scope.conversation(chat.graph);
        await ref.write(
          context,
          (db) => db.addIntent(
            chat.profile,
            qoi
                ? SettingContent(
                    scope: scope,
                    setting: const Kept(
                      Setting.pictureFormat(PictureEncoding.qoi),
                    ),
                  )
                : ClearSetting(scope: scope, kind: Setting.pictureFormatKind),
          ),
        );
      },
    );
  }
}

/// Toggle hiding bytes after a null byte in this friend's messages.
final class _HideAfterZero extends ConsumerWidget {
  final ChatRef chat;

  const _HideAfterZero({required this.chat});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    final graph = chat.graph.toJson();
    return SwitchListTile(
      secondary: const Icon(Icons.visibility_off_outlined),
      title: Text(l10n.hideAfterZero),
      subtitle: Text(l10n.hideAfterZeroHint),
      value: ref.watch(
        profileProvider(chat.profile).select(
          (profile) =>
              profile.value?.settings.hiddenAfterZero.contains(graph) ?? false,
        ),
      ),
      onChanged: (hide) => ref.write(
        context,
        (db) => db.updateProfileSettings(
          chat.profile,
          (s) => s.copyWith(
            hiddenAfterZero: [
              for (final other in s.hiddenAfterZero)
                if (other != graph) other,
              if (hide) graph,
            ],
          ),
        ),
      ),
    );
  }
}

/// Display a copyable friend public key or group chat ID.
final class _Key extends StatelessWidget {
  final String title;
  final String value;
  final String copied;

  const _Key({required this.title, required this.value, required this.copied});

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return ListTile(
      title: Text(title),
      subtitle: Text(value, style: const TextStyle(fontFamily: 'monospace')),
      trailing: IconButton(
        icon: const Icon(Icons.copy),
        tooltip: l10n.copy,
        onPressed: () => copyText(ScaffoldMessenger.of(context), value, copied),
      ),
    );
  }
}

// Ordinary users and online friends need no label.
String? _roleText(AppLocalizations l10n, Role? role) => switch (role) {
  Role.founder => l10n.roleFounder,
  Role.moderator => l10n.roleModerator,
  Role.observer => l10n.roleObserver,
  Role.user || null => null,
};

String? _statusText(AppLocalizations l10n, UserStatus? status) =>
    switch (status) {
      UserStatus.away => l10n.statusAway,
      UserStatus.busy => l10n.statusBusy,
      UserStatus.online || null => null,
    };

Widget? _subtitle(List<String?> parts) => switch (parts.nonNulls.join(', ')) {
  '' => null,
  final text => Text(text),
};

/// Only online friends can be invited.
final class _InviteFriends extends ConsumerWidget {
  final ChatId chat;
  final Id<Profiles> profile;

  const _InviteFriends({required this.chat, required this.profile});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    return ListTile(
      leading: const Icon(Icons.person_add_outlined),
      title: Text(l10n.inviteFriends),
      onTap: () async {
        final friends = [
          for (final chat
              in ref.read(chatsForProfileProvider(profile)).value ??
                  const <ChatSummary>[])
            if (chat.key is PublicKey && chat.online == true) chat,
        ];
        final friend = await showDialog<ChatSummary>(
          context: context,
          builder: (dialog) => SimpleDialog(
            title: Text(l10n.inviteFriends),
            children: [
              if (friends.isEmpty)
                Padding(
                  padding: const EdgeInsets.all(24),
                  child: Text(l10n.noFriendsOnline),
                ),
              for (final friend in friends)
                SimpleDialogOption(
                  onPressed: () => Navigator.pop(dialog, friend),
                  child: Text(friend.name ?? l10n.defaultContactName),
                ),
            ],
          ),
        );
        if (friend == null || !context.mounted) {
          return;
        }
        final messenger = ScaffoldMessenger.of(context);
        final invited = l10n.invitedFriend(
          friend.name ?? l10n.defaultContactName,
        );
        final content = InviteToChat(
          chat: chat,
          friend: friend.key as PublicKey,
        );
        if (await ref.write(context, (db) => db.addIntent(profile, content))) {
          messenger.showSnackBar(SnackBar(content: Text(invited)));
        }
      },
    );
  }
}
