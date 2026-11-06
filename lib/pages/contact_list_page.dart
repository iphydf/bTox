import 'package:btox/l10n/generated/app_localizations.dart';
import 'package:btox/logger.dart';
import 'package:btox/models/chat_texts.dart';
import 'package:btox/models/chat_view.dart';
import 'package:btox/models/connection_status.dart';
import 'package:btox/models/content.dart';
import 'package:btox/models/crypto.dart';
import 'package:btox/models/id.dart';
import 'package:btox/models/persistence.dart';
import 'package:btox/pages/add_page.dart';
import 'package:btox/pages/call_page.dart';
import 'package:btox/pages/chat_page.dart';
import 'package:btox/pages/user_profile_page.dart';
import 'package:btox/providers/calls.dart';
import 'package:btox/providers/chats.dart';
import 'package:btox/providers/connection_status.dart';
import 'package:btox/providers/profiles.dart';
import 'package:btox/sync/account.dart';
import 'package:btox/sync/event.dart';
import 'package:btox/widgets/add_profile_dialog.dart';
import 'package:btox/widgets/avatar_title.dart';
import 'package:btox/widgets/call_entry.dart';
import 'package:btox/widgets/chat_avatar.dart';
import 'package:btox/widgets/chat_invite_list_item.dart';
import 'package:btox/widgets/chat_list_item.dart';
import 'package:btox/widgets/database_write.dart';
import 'package:btox/widgets/dates.dart';
import 'package:btox/widgets/friend_request_list_item.dart';
import 'package:btox/widgets/load_failed.dart';
import 'package:btox/widgets/main_menu.dart';
import 'package:btox/widgets/mute_chat.dart';
import 'package:btox/widgets/passphrase_dialog.dart';
import 'package:btox/widgets/profile_avatar.dart';
import 'package:btox/widgets/remove_chat.dart';
import 'package:btox/widgets/tox_id_view.dart';
import 'package:flutter/material.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

const _logger = Logger(['ContactListPage']);

enum _Tab { chats, calls }

final class ContactListPage extends HookConsumerWidget {
  const ContactListPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    final tab = useState(_Tab.chats);
    final profile = ref.watch(currentProfileProvider);

    if (profile == null) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }

    final requests = ref
        .watch(friendRequestsProvider(profile.id))
        .entries
        .toList();
    final invites = ref.watch(chatInvitesProvider(profile.id));
    final friends = ref.watch(accountProvider(profile.id)).value?.friends;
    final me = ref.watch(profileIdentityProvider(profile));
    Future<void> answer(
      EventId id,
      AccountInvite invite, {
      required bool join,
    }) async {
      String? password;
      // Tox checks the group password only after accepting the invite. It only
      // accepts each invite once.
      if (join && invite.kind == ChatKind.group) {
        final entered = await showPassphraseDialog(
          context,
          title: invite.name,
          action: l10n.join,
          run: (password) => password,
          optional: true,
          helper: l10n.groupPasswordHelper,
        );
        if (entered == null) {
          return;
        }
        password = entered.isEmpty ? null : entered;
      }
      if (context.mounted) {
        await ref.write(
          context,
          (db) => db.addIntent(
            profile.id,
            AnswerInvite(invite: id, join: join, password: password),
          ),
        );
      }
    }

    Future<void> want(
      PublicKey pk, {
      required bool wanted,
      bool deleteChat = false,
    }) async {
      await ref.write(
        context,
        (db) => db.addIntent(
          profile.id,
          wanted ? WantFriend(pk: pk) : UnwantFriend(pk: pk),
          deleteChat: deleteChat,
        ),
      );
    }

    final chats = ref.watch(chatsForProfileProvider(profile.id));
    final unread =
        requests.length +
        invites.where((i) => i.$2.status == InviteStatus.pending).length +
        (chats.value ?? const <ChatSummary>[])
            .where((c) => c.mute == null)
            .fold(0, (n, c) => n + c.unread);

    void add() => Navigator.push(context, AddPage.route(profile));

    return Scaffold(
      drawer: MainMenu(
        profile: profile,
        onAddProfile: () => addProfile(context, ref),
      ),
      appBar: AppBar(
        title: AvatarTitle(
          avatar: ProfileAvatar(profile),
          title: profileName(l10n, me.name),
          subtitle: connectionStatusText(
            l10n,
            ref.watch(connectionStatusProvider),
          ),
          onTap: () => Navigator.push(
            context,
            MaterialPageRoute<void>(
              builder: (_) => UserProfilePage(profileId: profile.id),
            ),
          ),
        ),
      ),
      body: switch (tab.value) {
        _Tab.calls => _Calls(profile: profile.id),
        _Tab.chats => chats.when(
          data: (chats) {
            if (requests.isEmpty && invites.isEmpty && chats.isEmpty) {
              return _Empty(
                icon: Icons.chat_bubble_outline,
                title: l10n.noChats,
                hint: l10n.noChatsHint,
                actions: [
                  FilledButton(onPressed: add, child: Text(l10n.addFriend)),
                  FilledButton.tonal(
                    onPressed: () => copyToxId(context, me.address),
                    child: Text(l10n.copyToxId),
                  ),
                ],
              );
            }
            final above = requests.length + invites.length;
            return ListView.builder(
              // Leave room for the add button below the last chat.
              padding: const EdgeInsets.only(bottom: 88),
              itemCount: above + chats.length,
              itemBuilder: (context, index) {
                if (index < requests.length) {
                  final MapEntry(key: pk, value: message) = requests[index];
                  return FriendRequestListItem(
                    publicKey: pk,
                    message: message,
                    onAccept: () => want(pk, wanted: true),
                    onReject: () => want(pk, wanted: false),
                  );
                }
                if (index < above) {
                  final (event, invite) = invites[index - requests.length];
                  return ChatInviteListItem(
                    invite: invite,
                    text: inviteText(l10n, invite, friends?[invite.from]?.name),
                    onAnswer: ({required join}) =>
                        answer(event, invite, join: join),
                  );
                }
                return ChatListItem(
                  chat: chats[index - above],
                  onTap: (chat) {
                    _logger.d('Opening chat ${chat.ref}');
                    Navigator.push(context, ChatPage.route(chat.ref));
                  },
                  onLongPress: (chat) => _chatActions(context, ref, chat),
                );
              },
            );
          },
          loading: () => const Center(child: CircularProgressIndicator()),
          error: (_, _) => const LoadFailed(),
        ),
      },
      bottomNavigationBar: NavigationBar(
        selectedIndex: tab.value.index,
        onDestinationSelected: (index) => tab.value = _Tab.values[index],
        destinations: [
          NavigationDestination(
            icon: Badge(
              isLabelVisible: unread > 0,
              label: Text('$unread'),
              child: const Icon(Icons.chat_bubble_outline),
            ),
            selectedIcon: Badge(
              isLabelVisible: unread > 0,
              label: Text('$unread'),
              child: const Icon(Icons.chat_bubble),
            ),
            label: l10n.chats,
          ),
          NavigationDestination(
            icon: const Icon(Icons.call_outlined),
            selectedIcon: const Icon(Icons.call),
            label: l10n.calls,
          ),
        ],
      ),
      floatingActionButton: tab.value != _Tab.chats
          ? null
          : FloatingActionButton(
              key: const Key('addButton'),
              onPressed: add,
              tooltip: l10n.addFriendOrGroup,
              child: const Icon(Icons.add),
            ),
    );
  }

  Future<void> _chatActions(
    BuildContext context,
    WidgetRef ref,
    ChatSummary chat,
  ) async {
    final l10n = AppLocalizations.of(context)!;
    final merged =
        (ref.read(chatMergeProvider(chat.ref))?.sides.length ?? 0) > 1;
    final picked = await showModalBottomSheet<_ChatAction>(
      context: context,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: Icon(
                chat.mute == null
                    ? Icons.notifications_off_outlined
                    : Icons.notifications_outlined,
              ),
              title: Text(chat.mute == null ? l10n.muteChat : l10n.unmuteChat),
              onTap: () => Navigator.pop(
                context,
                chat.mute == null ? _ChatAction.mute : _ChatAction.unmute,
              ),
            ),
            if (chat.key is PublicKey)
              ListTile(
                leading: const Icon(Icons.delete_outline),
                title: Text(l10n.removeFriend),
                onTap: () => Navigator.pop(context, _ChatAction.remove),
              ),
            // Hide Leave on merged chats, because it would only leave one of
            // the underlying chats.
            if (chat.chatId != null && !merged)
              ListTile(
                leading: const Icon(Icons.logout),
                title: Text(l10n.leaveChat),
                onTap: () => Navigator.pop(context, _ChatAction.leave),
              ),
          ],
        ),
      ),
    );
    if (picked == null || !context.mounted) {
      return;
    }
    switch (picked) {
      case _ChatAction.mute:
        await muteChat(context, ref, chat);
      case _ChatAction.unmute:
        await unmuteChat(context, ref, chat.ref);
      case _ChatAction.remove:
        await removeFriend(context, ref, chat, chat.key as PublicKey);
      case _ChatAction.leave:
        await leaveChat(context, ref, chat);
    }
  }
}

enum _ChatAction { mute, unmute, remove, leave }

/// Placeholder widget shown when a tab is empty.
final class _Empty extends StatelessWidget {
  final IconData icon;
  final String title;
  final String? hint;
  final List<Widget> actions;

  const _Empty({
    required this.icon,
    required this.title,
    this.hint,
    this.actions = const [],
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 48, color: theme.colorScheme.outline),
            const SizedBox(height: 16),
            Text(title, style: theme.textTheme.titleMedium),
            if (hint case final hint?) ...[
              const SizedBox(height: 4),
              Text(
                hint,
                textAlign: TextAlign.center,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
            if (actions.isNotEmpty) const SizedBox(height: 16),
            ...actions,
          ],
        ),
      ),
    );
  }
}

final class _Calls extends ConsumerWidget {
  final Id<Profiles> profile;

  const _Calls({required this.profile});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    final calls = ref.watch(callHistoryProvider(profile));
    final canCall = ref.watch(canCallProvider(profile));
    final Widget list;
    if (calls.isEmpty) {
      list = _Empty(
        icon: Icons.call,
        title: l10n.noCalls,
        hint: canCall ? null : l10n.callsNotAvailable,
      );
    } else {
      list = ListView.builder(
        itemCount: calls.length,
        itemBuilder: (context, index) {
          final (:chat, :entry) = calls[index];
          final call = entry.content as CallContent;
          final color = call.missed ? theme.colorScheme.error : null;
          return ListTile(
            leading: ChatAvatar.of(chat),
            title: Text(
              chat.name ?? l10n.defaultContactName,
              style: TextStyle(color: color),
            ),
            subtitle: Row(
              children: [
                Icon(callIcon(call), size: 16, color: color),
                const SizedBox(width: 4),
                Flexible(
                  child: Text(
                    recentText(context, entry.timestamp),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                if (call.duration case final duration?) ...[
                  const SizedBox(width: 8),
                  Text(
                    durationText(duration),
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ],
            ),
            trailing: switch (chat.key) {
              final PublicKey friend when canCall => IconButton(
                icon: const Icon(Icons.call),
                tooltip: l10n.voiceCall,
                onPressed: chat.online == true
                    ? () => startCall(context, chat.ref, friend)
                    : null,
              ),
              _ => null,
            },
            onTap: () => Navigator.push(context, ChatPage.route(chat.ref)),
          );
        },
      );
    }
    return Column(
      children: [
        if (canCall) const RingOverLockScreenBanner(),
        Expanded(child: list),
      ],
    );
  }
}
