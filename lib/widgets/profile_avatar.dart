import 'package:btox/db/database.dart';
import 'package:btox/providers/chats.dart';
import 'package:btox/providers/connection_status.dart';
import 'package:btox/widgets/chat_avatar.dart';
import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

/// The avatar of one of our own profiles.
final class ProfileAvatar extends ConsumerWidget {
  final Profile profile;
  final double size;

  const ProfileAvatar(this.profile, {super.key, this.size = 40});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final me = ref.watch(profileIdentityProvider(profile));
    return ChatAvatar(
      bytes: me.address.publicKey,
      profile: profile.id,
      avatar: me.avatar,
      online:
          ref.watch(connectionStatusesProvider)?[profile.id]?.online ?? false,
      size: size,
    );
  }
}
