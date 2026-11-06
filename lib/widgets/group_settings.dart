import 'dart:convert';

import 'package:btox/l10n/generated/app_localizations.dart';
import 'package:btox/models/chat_details.dart';
import 'package:btox/sync/event.dart';
import 'package:btox/sync/fact.dart';
import 'package:btox/widgets/database_write.dart';
import 'package:btox/widgets/section_header.dart';
import 'package:btox/widgets/text_dialog.dart';
import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:toxcore/tox_constants.dart';

// Tox counts members in a uint16_t.
const _maxPeerLimit = 0xffff;

/// Group options that only the founder can change.
final class GroupSettings extends ConsumerWidget {
  final GroupChat group;
  final ChatDetails details;

  const GroupSettings({super.key, required this.group, required this.details});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    Future<void> want(FactValue value) => wantFact(
      context,
      ref,
      details.summary.ref.profile,
      Subject.chat(group),
      value,
    );
    final private = details.privacy == Privacy.private;
    final password = details.password ?? '';
    return Column(
      children: [
        SectionHeader(l10n.groupSettings),
        SwitchListTile(
          title: Text(l10n.privateGroup),
          subtitle: Text(
            private ? l10n.privateGroupHint : l10n.publicGroupHint,
          ),
          value: private,
          onChanged: (on) =>
              want(FactValue.privacy(on ? Privacy.private : Privacy.public)),
        ),
        SwitchListTile(
          title: Text(l10n.topicLock),
          subtitle: Text(l10n.topicLockHint),
          value: details.topicLock ?? false,
          onChanged: (on) => want(FactValue.topicLock(on)),
        ),
        ListTile(
          title: Text(l10n.whoCanSpeak),
          subtitle: Text(
            _voiceText(l10n, details.voiceState ?? VoiceState.everyone),
          ),
          onTap: () async {
            final voice = await showDialog<VoiceState>(
              context: context,
              builder: (dialog) => SimpleDialog(
                title: Text(l10n.whoCanSpeak),
                children: [
                  for (final voice in VoiceState.values)
                    SimpleDialogOption(
                      onPressed: () => Navigator.pop(dialog, voice),
                      child: Text(_voiceText(l10n, voice)),
                    ),
                ],
              ),
            );
            if (voice != null) {
              await want(FactValue.voiceState(voice));
            }
          },
        ),
        ListTile(
          title: Text(l10n.peerLimit),
          subtitle: Text('${details.peerLimit ?? ''}'),
          onTap: () async {
            final limit = await askText(
              context,
              title: l10n.peerLimit,
              initial: '${details.peerLimit ?? ''}',
              number: true,
              validator: (text) => switch (int.tryParse(text)) {
                final n? when n >= 1 && n <= _maxPeerLimit => null,
                _ => l10n.peerLimitInvalid(_maxPeerLimit),
              },
            );
            if (limit != null) {
              await want(FactValue.peerLimit(int.parse(limit)));
            }
          },
        ),
        ListTile(
          title: Text(l10n.groupPassword),
          subtitle: Text(
            password.isEmpty ? l10n.groupPasswordOff : l10n.groupPasswordOn,
          ),
          onTap: () async {
            final entered = await askText(
              context,
              title: l10n.groupPassword,
              initial: password,
              helper: l10n.groupPasswordEmptyForNone,
              validator: (text) =>
                  utf8.encode(text).length > toxGroupMaxPasswordLength
                  ? l10n.groupPasswordTooLong
                  : null,
            );
            if (entered != null) {
              await want(FactValue.password(entered));
            }
          },
        ),
      ],
    );
  }
}

String _voiceText(AppLocalizations l10n, VoiceState voice) => switch (voice) {
  VoiceState.everyone => l10n.voiceEveryone,
  VoiceState.moderators => l10n.voiceModerators,
  VoiceState.founder => l10n.voiceFounder,
};
