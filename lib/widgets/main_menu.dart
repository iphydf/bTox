import 'package:btox/db/database.dart';
import 'package:btox/l10n/generated/app_localizations.dart';
import 'package:btox/pages/settings_page.dart';
import 'package:btox/pages/user_profile_page.dart';
import 'package:btox/providers/profiles.dart';
import 'package:btox/widgets/database_write.dart';
import 'package:btox/widgets/profile_tile.dart';
import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

final class MainMenu extends ConsumerWidget {
  final Profile profile;
  final void Function() onAddProfile;

  const MainMenu({
    super.key,
    required this.profile,
    required this.onAddProfile,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;

    void open(Widget page) {
      Navigator.pop(context); // close drawer before navigating away
      Navigator.push(context, MaterialPageRoute(builder: (context) => page));
    }

    return NavigationDrawer(
      children: [
        Padding(
          padding: const EdgeInsets.all(16),
          child: Text(
            l10n.profiles,
            style: Theme.of(context).textTheme.titleSmall,
          ),
        ),
        for (final other
            in ref.watch(profilesProvider).value ?? const <Profile>[])
          ProfileTile(
            other,
            selected: other.id == profile.id,
            onTap: () {
              ref.write(context, (db) => db.signIn(other.id));
              Navigator.pop(context); // close drawer before switching
            },
          ),
        ListTile(
          leading: const Icon(Icons.add),
          title: Text(l10n.addProfile),
          onTap: () {
            Navigator.pop(context); // close drawer before showing the dialog
            onAddProfile();
          },
        ),
        const Divider(),
        ListTile(
          leading: const Icon(Icons.person),
          title: Text(l10n.menuProfile),
          onTap: () => open(UserProfilePage(profileId: profile.id)),
        ),
        ListTile(
          leading: const Icon(Icons.settings),
          title: Text(l10n.menuSettings),
          onTap: () => open(SettingsPage(profile: profile)),
        ),
      ],
    );
  }
}
