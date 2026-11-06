import 'dart:typed_data';

import 'package:btox/attachments/avatar_picture.dart';
import 'package:btox/db/database.dart';
import 'package:btox/l10n/generated/app_localizations.dart';
import 'package:btox/logger.dart';
import 'package:btox/models/chat_texts.dart';
import 'package:btox/models/connection_status.dart';
import 'package:btox/models/crypto.dart';
import 'package:btox/models/id.dart';
import 'package:btox/models/persistence.dart';
import 'package:btox/models/profile_settings.dart';
import 'package:btox/providers/chats.dart';
import 'package:btox/providers/connection_status.dart';
import 'package:btox/providers/profiles.dart';
import 'package:btox/sync/account.dart';
import 'package:btox/sync/fact.dart';
import 'package:btox/widgets/confirm_dialog.dart';
import 'package:btox/widgets/database_write.dart';
import 'package:btox/widgets/dates.dart';
import 'package:btox/widgets/delete_profile.dart';
import 'package:btox/widgets/form_section.dart';
import 'package:btox/widgets/load_failed.dart';
import 'package:btox/widgets/nickname_field.dart';
import 'package:btox/widgets/profile_avatar.dart';
import 'package:btox/widgets/section_header.dart';
import 'package:btox/widgets/status_message_field.dart';
import 'package:btox/widgets/tox_id_view.dart';
import 'package:crypto/crypto.dart' show sha256;
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

const _logger = Logger(['UserProfilePage']);

final class UserProfilePage extends ConsumerWidget {
  final Id<Profiles> profileId;

  const UserProfilePage({super.key, required this.profileId});

  @override
  Widget build(BuildContext context, WidgetRef ref) => Scaffold(
    appBar: AppBar(title: Text(AppLocalizations.of(context)!.me)),
    body: ref
        .watch(profileProvider(profileId))
        .when(
          // Keep showing the profile while the page closes after deleting it.
          skipError: true,
          data: _Me.new,
          loading: () => const Center(child: CircularProgressIndicator()),
          error: (_, _) => const LoadFailed(),
        ),
  );
}

final class _Me extends ConsumerWidget {
  final Profile profile;

  const _Me(this.profile);

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    final error = Theme.of(context).colorScheme.error;
    final me = ref.watch(profileIdentityProvider(profile));
    final name = profileName(l10n, me.name);
    final linked = profile.home != null;

    Future<void> logOut() async {
      if (!await confirm(
            context,
            title: l10n.logout,
            message: l10n.logoutMessage(name),
            action: l10n.logout,
          ) ||
          !context.mounted) {
        return;
      }
      _logger.d('Signing out profile ${profile.id}');
      final signedOut = ref.write(context, (db) => db.signOut(profile.id));
      Navigator.pop(context);
      await signedOut;
    }

    // A `ListView` would lose the text of fields that scroll out of view.
    return SingleChildScrollView(
      child: SafeArea(
        top: false,
        child: Column(
          children: [
            const SizedBox(height: 8),
            ProfileAvatar(profile, size: 96),
            if (linked) const SizedBox(height: 8) else _AvatarPicker(profile),
            Text(
              connectionStatusText(
                l10n,
                ref.watch(connectionStatusesProvider)?[profile.id],
              ),
            ),
            // Edit a linked account on the device running it for now.
            if (linked)
              ListTile(title: Text(name), subtitle: Text(me.statusMessage))
            else
              _NameAndStatus(profile),
            SectionHeader(l10n.toxId),
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                child: Text(l10n.toxIdHint),
              ),
            ),
            ToxIdQrCode(address: me.address),
            ToxIdView(address: me.address),
            if (linked) _AccountDevices(profile),
            const Divider(),
            ListTile(
              leading: const Icon(Icons.logout),
              title: Text(l10n.logout),
              onTap: logOut,
            ),
            ListTile(
              leading: Icon(Icons.delete_outline, color: error),
              title: Text(l10n.deleteProfile, style: TextStyle(color: error)),
              onTap: () => deleteProfileIfConfirmed(
                context,
                ref,
                profile,
                name,
                confirmed: () {
                  if (context.mounted) {
                    Navigator.pop(context);
                  }
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}

final class _NameAndStatus extends HookConsumerWidget {
  final Profile profile;

  const _NameAndStatus(this.profile);

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final formKey = useMemoized(GlobalKey<FormState>.new);
    final ProfileSettings(:nickname, :statusMessage) = profile.settings;
    final nameController = useTextEditingController(text: nickname);
    final statusController = useTextEditingController(text: statusMessage);
    final newName = useValueListenable(nameController).text;
    final newStatus = useValueListenable(statusController).text;

    void save() {
      if (formKey.currentState!.validate()) {
        ref.write(
          context,
          (db) => db.updateProfileSettings(
            profile.id,
            (s) => s.copyWith(nickname: newName, statusMessage: newStatus),
          ),
        );
      }
    }

    return FormSection(
      formKey: formKey,
      action: AppLocalizations.of(context)!.save,
      onSubmit: newName == nickname && newStatus == statusMessage ? null : save,
      children: [
        NicknameField(controller: nameController),
        StatusMessageField(controller: statusController),
      ],
    );
  }
}

final class _AvatarPicker extends ConsumerWidget {
  final Profile profile;

  const _AvatarPicker(this.profile);

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;

    Future<void> choose() async {
      final picked = await FilePicker.platform.pickFiles(
        type: FileType.image,
        withData: true,
      );
      final bytes = picked?.files.singleOrNull?.bytes;
      if (bytes == null) {
        return;
      }
      final avatar = await avatarPicture(bytes);
      if (!context.mounted) {
        return;
      }
      if (avatar == null) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(l10n.avatarUnusable)));
        return;
      }
      final blob = BlobId(Uint8List.fromList(sha256.convert(avatar).bytes));
      await ref.write(context, (db) async {
        await db.setAvatar(profile.id, blob, avatar);
        await db.updateProfileSettings(
          profile.id,
          (s) => s.copyWith(avatar: blob),
        );
      });
    }

    final hasAvatar = profile.settings.avatar != null;
    return OverflowBar(
      alignment: MainAxisAlignment.center,
      overflowAlignment: OverflowBarAlignment.center,
      children: [
        TextButton.icon(
          icon: const Icon(Icons.photo_outlined),
          label: Text(hasAvatar ? l10n.avatarChange : l10n.avatarChoose),
          onPressed: choose,
        ),
        if (hasAvatar)
          TextButton.icon(
            icon: const Icon(Icons.delete_outline),
            label: Text(l10n.avatarRemove),
            onPressed: () => ref.write(
              context,
              (db) => db.updateProfileSettings(
                profile.id,
                (s) => s.copyWith(avatar: null),
              ),
            ),
          ),
      ],
    );
  }
}

/// Devices of a linked account. The home device comes first, this device
/// second, and the others by name.
final class _AccountDevices extends ConsumerWidget {
  final Profile profile;

  const _AccountDevices(this.profile);

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    final account = ref.watch(accountProvider(profile.id)).value;
    final live = ref.watch(liveFactsProvider(profile.id)).value ?? Facts();
    final home = profile.home?.publicKey;
    final me = profile.publicKey;
    if (account == null || account.devices.isEmpty) {
      return const SizedBox.shrink();
    }
    int order(PublicKey pk) => pk == home ? 0 : (pk == me ? 1 : 2);
    final devices = account.devices.entries.toList()
      ..sort(
        (a, b) => order(a.key) != order(b.key)
            ? order(a.key) - order(b.key)
            : a.value.compareTo(b.value),
      );
    String? status(PublicKey pk) {
      if (pk == home || pk == me) {
        return null;
      }
      if (isOnline(live, pk)) {
        return l10n.online;
      }
      final last = live.find(
        Subject.friend(pk),
        (v) => v is LastOnlineValue ? v.time : null,
      );
      return last == null
          ? l10n.offline
          : l10n.lastOnline(
              dayAndTimeText(
                context,
                DateTime.fromMillisecondsSinceEpoch(last),
              ),
            );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SectionHeader(l10n.accountDevices),
        for (final MapEntry(key: pk, value: name) in devices)
          ListTile(
            title: Text(switch (account.deviceInfos[pk]) {
              AccountDeviceInfo(:final app, :final host)
                  when app.isNotEmpty && host.isNotEmpty =>
                l10n.deviceOnHost(app, host),
              AccountDeviceInfo(:final app) when app.isNotEmpty => app,
              _ => name,
            }),
            subtitle: Text(
              [
                account.deviceInfos[pk]?.os ?? '',
                if (pk == home) l10n.homeDevice,
                if (pk == me) l10n.thisDevice,
                status(pk) ?? '',
              ].where((part) => part.isNotEmpty).join(' · '),
            ),
          ),
      ],
    );
  }
}
