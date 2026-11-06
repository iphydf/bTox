import 'dart:convert';
import 'dart:typed_data';

import 'package:btox/db/database.dart';
import 'package:btox/l10n/generated/app_localizations.dart';
import 'package:btox/models/crypto.dart';
import 'package:btox/providers/chats.dart';
import 'package:btox/sync/event.dart';
import 'package:btox/sync/fact.dart';
import 'package:btox/widgets/database_write.dart';
import 'package:btox/widgets/form_section.dart';
import 'package:btox/widgets/friend_request_message_field.dart';
import 'package:btox/widgets/section_header.dart';
import 'package:btox/widgets/tox_id_field.dart';
import 'package:btox/widgets/tox_id_view.dart';
import 'package:convert/convert.dart';
import 'package:flutter/material.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:toxcore/tox_constants.dart';

/// Page to add friends and groups.
final class AddPage extends ConsumerWidget {
  final Profile profile;

  const AddPage({super.key, required this.profile});

  static Route<void> route(Profile profile) =>
      MaterialPageRoute(builder: (_) => AddPage(profile: profile));

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    final me = ref.watch(profileIdentityProvider(profile));
    return Scaffold(
      appBar: AppBar(title: Text(l10n.add)),
      // A `ListView` would lose the text of fields that scroll out of view.
      body: SingleChildScrollView(
        child: SafeArea(
          top: false,
          child: Column(
            children: [
              SectionHeader(l10n.theirToxId),
              _AddFriend(profile, name: me.name ?? ''),
              SectionHeader(l10n.orGiveThemYours),
              ToxIdView(address: me.address),
              SectionHeader(l10n.startGroup),
              _StartGroup(profile),
              SectionHeader(l10n.joinGroup),
              _JoinGroup(profile),
            ],
          ),
        ),
      ),
    );
  }
}

/// Write [content] and leave the page.
Future<void> _add(
  BuildContext context,
  WidgetRef ref,
  Profile profile,
  EventContent content,
) async {
  final navigator = Navigator.of(context);
  if (await ref.write(context, (db) => db.addIntent(profile.id, content))) {
    navigator.pop();
  }
}

final class _AddFriend extends HookConsumerWidget {
  final Profile profile;
  final String name;

  const _AddFriend(this.profile, {required this.name});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    final formKey = useMemoized(GlobalKey<FormState>.new);
    final toxId = useTextEditingController();
    final message = useTextEditingController(
      text: l10n.defaultAddContactMessage(name),
    );

    void submit() {
      if (formKey.currentState!.validate()) {
        final address = ToxAddress.fromString(toxIdOf(toxId.text));
        _add(
          context,
          ref,
          profile,
          WantFriend(
            pk: address.publicKey,
            requestMessage: message.text,
            nospam: address.nospam,
          ),
        );
      }
    }

    return FormSection(
      formKey: formKey,
      action: l10n.sendFriendRequest,
      onSubmit: submit,
      children: [
        ToxIdField(
          controller: toxId,
          // Exclude both this device and the home device (for linked accounts).
          own: {profile.publicKey, ?profile.home?.publicKey},
        ),
        FriendRequestMessageField(
          controller: message,
          onEditingComplete: submit,
        ),
      ],
    );
  }
}

enum _Founding { privateGroup, publicGroup, conference }

final class _StartGroup extends HookConsumerWidget {
  final Profile profile;

  const _StartGroup(this.profile);

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    final formKey = useMemoized(GlobalKey<FormState>.new);
    final name = useTextEditingController();
    final founding = useState(_Founding.privateGroup);

    void submit() {
      if (formKey.currentState!.validate()) {
        _add(
          context,
          ref,
          profile,
          NewChat(
            kind: founding.value == _Founding.conference
                ? ChatKind.conference
                : ChatKind.group,
            name: name.text.trim(),
            privacy: founding.value == _Founding.publicGroup
                ? Privacy.public
                : Privacy.private,
          ),
        );
      }
    }

    return FormSection(
      formKey: formKey,
      action: l10n.start,
      onSubmit: submit,
      children: [
        TextFormField(
          key: const Key('groupName'),
          controller: name,
          decoration: InputDecoration(labelText: l10n.groupName),
          validator: (text) => switch (utf8.encode(text?.trim() ?? '')) {
            [] => l10n.groupNameEmpty,
            final bytes when bytes.length > toxGroupMaxGroupNameLength =>
              l10n.groupNameTooLong,
            _ => null,
          },
          onFieldSubmitted: (_) => submit(),
        ),
        RadioGroup<_Founding>(
          groupValue: founding.value,
          onChanged: (chosen) => founding.value = chosen!,
          child: Column(
            children: [
              for (final (value, title, hint) in [
                (
                  _Founding.privateGroup,
                  l10n.privateGroup,
                  l10n.privateGroupHint,
                ),
                (_Founding.publicGroup, l10n.publicGroup, l10n.publicGroupHint),
                // Linked devices cannot create conferences directly (only the
                // home device supports them).
                if (profile.home != null)
                  (_Founding.conference, l10n.conference, l10n.conferenceHint),
              ])
                RadioListTile(
                  contentPadding: EdgeInsets.zero,
                  value: value,
                  title: Text(title),
                  subtitle: Text(hint),
                ),
            ],
          ),
        ),
      ],
    );
  }
}

final class _JoinGroup extends HookConsumerWidget {
  final Profile profile;

  const _JoinGroup(this.profile);

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    final formKey = useMemoized(GlobalKey<FormState>.new);
    final chatId = useTextEditingController();
    final password = useTextEditingController();

    void submit() {
      if (formKey.currentState!.validate()) {
        _add(
          context,
          ref,
          profile,
          JoinChat(
            chatId: GroupChatId(
              Uint8List.fromList(hex.decode(withoutSpaces(chatId.text))),
            ),
            password: password.text.isEmpty ? null : password.text,
          ),
        );
      }
    }

    return FormSection(
      formKey: formKey,
      action: l10n.join,
      onSubmit: submit,
      children: [
        TextFormField(
          key: const Key('chatId'),
          controller: chatId,
          decoration: InputDecoration(labelText: l10n.chatId),
          validator: (text) =>
              RegExp(r'^[0-9a-fA-F]{64}$').hasMatch(withoutSpaces(text ?? ''))
              ? null
              : l10n.chatIdInvalid,
        ),
        TextFormField(
          controller: password,
          decoration: InputDecoration(
            labelText: l10n.groupPassword,
            helperText: l10n.groupPasswordHelper,
          ),
          validator: (text) =>
              utf8.encode(text ?? '').length > toxGroupMaxPasswordLength
              ? l10n.groupPasswordTooLong
              : null,
          onFieldSubmitted: (_) => submit(),
        ),
      ],
    );
  }
}
