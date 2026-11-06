import 'package:btox/l10n/generated/app_localizations.dart';
import 'package:btox/pages/create_profile_page.dart';
import 'package:btox/pages/link_account_page.dart';
import 'package:btox/widgets/import_profile.dart';
import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

enum _AddProfile { create, import, join }

/// Let the user choose how to add a profile.
Future<void> addProfile(BuildContext context, WidgetRef ref) async {
  final l10n = AppLocalizations.of(context)!;
  final picked = await showDialog<_AddProfile>(
    context: context,
    builder: (dialog) => SimpleDialog(
      title: Text(l10n.addProfile),
      children: [
        ListTile(
          title: Text(l10n.createNewProfile),
          onTap: () => Navigator.pop(dialog, _AddProfile.create),
        ),
        ListTile(
          title: Text(l10n.importFileOrBackup),
          onTap: () => Navigator.pop(dialog, _AddProfile.import),
        ),
        ListTile(
          title: Text(l10n.joinAccount),
          subtitle: Text(l10n.joinAccountHint),
          onTap: () => Navigator.pop(dialog, _AddProfile.join),
        ),
      ],
    ),
  );
  if (picked == null || !context.mounted) {
    return;
  }
  switch (picked) {
    case _AddProfile.create:
      await Navigator.push(
        context,
        MaterialPageRoute<void>(builder: (_) => const CreateProfilePage()),
      );
    case _AddProfile.import:
      await importProfileFile(context, ref);
    case _AddProfile.join:
      await Navigator.push(
        context,
        MaterialPageRoute<void>(builder: (_) => const LinkAccountPage()),
      );
  }
}
