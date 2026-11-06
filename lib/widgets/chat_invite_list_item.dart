import 'package:btox/l10n/generated/app_localizations.dart';
import 'package:btox/sync/account.dart';
import 'package:btox/widgets/circle_identicon.dart';
import 'package:btox/widgets/question_card.dart';
import 'package:flutter/material.dart';

final class ChatInviteListItem extends StatelessWidget {
  final AccountInvite invite;
  final String text;
  final void Function({required bool join}) onAnswer;

  const ChatInviteListItem({
    super.key,
    required this.invite,
    required this.text,
    required this.onAnswer,
  });

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final failed = invite.status == InviteStatus.failed;
    // The invite is spent if the chat rejected this account.
    final spent = failed && invite.chat != null;
    return QuestionCard(
      avatar: CircleIdenticon(bytes: invite.from),
      title: text,
      body: switch (invite.status) {
        InviteStatus.joining => Text(l10n.joiningInvite),
        InviteStatus.failed => Text(switch ((invite.needsPassword, spent)) {
          (true, _) => l10n.inviteNeedsPassword,
          (_, true) => l10n.inviteSpent,
          _ => l10n.inviteFailed,
        }),
        _ => null,
      },
      actions: [
        if (invite.status != InviteStatus.joining) ...[
          TextButton(
            onPressed: () => onAnswer(join: false),
            child: Text(l10n.decline),
          ),
          if (!spent)
            FilledButton(
              onPressed: () => onAnswer(join: true),
              child: Text(failed ? l10n.retryInvite : l10n.join),
            ),
        ],
      ],
    );
  }
}
