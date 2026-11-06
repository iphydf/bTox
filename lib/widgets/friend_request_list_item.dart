import 'package:btox/l10n/generated/app_localizations.dart';
import 'package:btox/models/crypto.dart';
import 'package:btox/widgets/circle_identicon.dart';
import 'package:btox/widgets/question_card.dart';
import 'package:flutter/material.dart';

final class FriendRequestListItem extends StatelessWidget {
  final PublicKey publicKey;
  final String message;
  final void Function() onAccept;
  final void Function() onReject;

  const FriendRequestListItem({
    super.key,
    required this.publicKey,
    required this.message,
    required this.onAccept,
    required this.onReject,
  });

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return QuestionCard(
      avatar: CircleIdenticon(bytes: publicKey),
      title: l10n.friendRequest,
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 8,
        children: [
          Text(publicKey.toJson()),
          // Strangers can send very long messages.
          Text(message, maxLines: 5, overflow: TextOverflow.ellipsis),
        ],
      ),
      actions: [
        TextButton(onPressed: onReject, child: Text(l10n.decline)),
        FilledButton(onPressed: onAccept, child: Text(l10n.acceptRequest)),
      ],
    );
  }
}
