import 'package:btox/db/database.dart';
import 'package:btox/l10n/generated/app_localizations.dart';
import 'package:btox/models/chat_texts.dart';
import 'package:btox/models/connection_status.dart';
import 'package:btox/providers/chats.dart';
import 'package:btox/providers/connection_status.dart';
import 'package:btox/widgets/profile_avatar.dart';
import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

/// List tile for one of our own profiles.
final class ProfileTile extends ConsumerWidget {
  final Profile profile;
  final bool selected;
  final void Function() onTap;
  final void Function()? onLongPress;

  const ProfileTile(
    this.profile, {
    super.key,
    this.selected = false,
    required this.onTap,
    this.onLongPress,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    return ListTile(
      selected: selected,
      leading: ProfileAvatar(profile),
      title: Text(
        profileName(l10n, ref.watch(profileIdentityProvider(profile)).name),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      subtitle: Text(
        profile.signedIn
            ? connectionStatusText(
                l10n,
                ref.watch(connectionStatusesProvider)?[profile.id],
              )
            : l10n.loggedOut,
      ),
      trailing: switch (ref
          .watch(chatsForProfileProvider(profile.id))
          .value
          ?.where((chat) => chat.mute == null)
          .fold(0, (sum, chat) => sum + chat.unread)) {
        null || 0 => null,
        final unread => Badge(label: Text('$unread')),
      },
      onTap: onTap,
      onLongPress: onLongPress,
    );
  }
}
