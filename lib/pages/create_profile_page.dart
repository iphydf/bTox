import 'package:btox/db/database.dart';
import 'package:btox/l10n/generated/app_localizations.dart';
import 'package:btox/logger.dart';
import 'package:btox/models/profile_settings.dart';
import 'package:btox/pages/link_account_page.dart';
import 'package:btox/providers/tox.dart';
import 'package:btox/widgets/database_write.dart';
import 'package:btox/widgets/import_profile.dart';
import 'package:btox/widgets/nickname_field.dart';
import 'package:btox/widgets/status_message_field.dart';
import 'package:flutter/material.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

const _logger = Logger(['CreateProfilePage']);

final class CreateProfilePage extends HookConsumerWidget {
  const CreateProfilePage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final nicknameController = useTextEditingController(text: 'Yanciman');
    final statusMessageController = useTextEditingController(
      text: 'Producing works of art in Kannywood',
    );
    final creating = useState(false);
    final l10n = AppLocalizations.of(context)!;

    return Scaffold(
      appBar: AppBar(title: Text(l10n.newProfile)),
      // Allow scrolling when the keyboard, screen size, or large text leaves
      // too little room.
      body: SingleChildScrollView(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 24),
              child: Image.asset(
                'assets/images/btox-icon.png',
                width: 200,
                height: 200,
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Column(
                spacing: 16,
                children: [
                  NicknameField(controller: nicknameController),
                  StatusMessageField(controller: statusMessageController),
                ],
              ),
            ),
            const Padding(padding: EdgeInsets.all(8)),
            FilledButton(
              key: const Key('createProfileButton'),
              onPressed: creating.value
                  ? null
                  : () async {
                      // Guard against a second tap before the button is
                      // disabled.
                      if (creating.value) {
                        return;
                      }
                      creating.value = true;
                      _logger.d('Creating new profile');
                      final created = await ref.write(context, (db) async {
                        final (secretKey, publicKey, nospam) = await ref.read(
                          newIdentityProvider.future,
                        );
                        await db.transaction(() async {
                          final id = await db.addProfile(
                            ProfilesCompanion.insert(
                              settings: ProfileSettings(
                                nickname: nicknameController.text,
                                statusMessage: statusMessageController.text,
                              ),
                              secretKey: secretKey,
                              publicKey: publicKey,
                              nospam: nospam,
                            ),
                          );
                          await db.signIn(id);
                          _logger.d('Created new profile with ID $id');
                        });
                      });
                      if (!created) {
                        creating.value = false;
                        return;
                      }
                      // On first start, this page is the home page instead.
                      if (context.mounted) {
                        Navigator.popUntil(context, (route) => route.isFirst);
                      }
                    },
              child: Text(l10n.create),
            ),
            // On first start, we don't have a menu with these options yet.
            if (!Navigator.canPop(context)) ...[
              const Padding(padding: EdgeInsets.all(8)),
              TextButton(
                onPressed: () => importProfileFile(context, ref),
                child: Text(l10n.importFileOrBackup),
              ),
              TextButton(
                onPressed: () => Navigator.push(
                  context,
                  MaterialPageRoute<void>(
                    builder: (_) => const LinkAccountPage(),
                  ),
                ),
                child: Text(l10n.joinAccount),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
