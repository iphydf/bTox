import 'package:btox/db/database.dart';
import 'package:btox/l10n/generated/app_localizations.dart';
import 'package:btox/models/chat_texts.dart';
import 'package:btox/providers/chats.dart';
import 'package:btox/providers/profiles.dart';
import 'package:btox/widgets/add_profile_dialog.dart';
import 'package:btox/widgets/database_write.dart';
import 'package:btox/widgets/delete_profile.dart';
import 'package:btox/widgets/profile_tile.dart';
import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

/// Home page while all profiles are logged out.
final class SelectProfilePage extends ConsumerWidget {
  const SelectProfilePage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    return Scaffold(
      appBar: AppBar(title: Text(l10n.profiles)),
      body: ListView(
        children: [
          for (final profile
              in ref.watch(profilesProvider).value ?? const <Profile>[])
            ProfileTile(
              profile,
              onTap: () => ref.write(context, (db) => db.signIn(profile.id)),
              onLongPress: () => deleteProfileIfConfirmed(
                context,
                ref,
                profile,
                profileName(
                  l10n,
                  ref.read(profileIdentityProvider(profile)).name,
                ),
              ),
            ),
        ],
      ),
      floatingActionButton: FloatingActionButton(
        tooltip: l10n.addProfile,
        onPressed: () => addProfile(context, ref),
        child: const Icon(Icons.add),
      ),
    );
  }
}
