import 'package:btox/l10n/generated/app_localizations.dart';
import 'package:btox/logger.dart';
import 'package:btox/models/chat_view.dart';
import 'package:btox/models/crypto.dart';
import 'package:btox/sync/event.dart';
import 'package:btox/sync/fact.dart';
import 'package:btox/widgets/confirm_dialog.dart';
import 'package:btox/widgets/database_write.dart';
import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

const _logger = Logger(['RemoveChat']);

/// Confirm with the user and leave the group or conference [chat], returning
/// whether we left.
Future<bool> leaveChat(
  BuildContext context,
  WidgetRef ref,
  ChatSummary chat,
) async {
  final l10n = AppLocalizations.of(context)!;
  final name = chat.name ?? l10n.defaultContactName;
  final leave = await confirm(
    context,
    title: l10n.leaveChat,
    message: l10n.leaveChatMessage(name),
    action: l10n.leave,
  );
  if (!leave || !context.mounted) {
    return false;
  }
  _logger.i('Leaving ${chat.ref.graph}');
  final messenger = ScaffoldMessenger.of(context);
  // Record a leave wish so the home device leaves the chat and updates other
  // devices.
  final wish = Wish(
    subject: Subject.chat(chat.chatId!),
    value: const FactValue.joined(false),
  );
  final left = await ref.write(
    context,
    (db) => db.addIntent(chat.ref.profile, wish),
  );
  if (left) {
    messenger.showSnackBar(SnackBar(content: Text(l10n.chatLeft(name))));
  }
  return left;
}

/// Confirm with the user before removing the [friend] of [chat], returning
/// whether they were removed.
Future<bool> removeFriend(
  BuildContext context,
  WidgetRef ref,
  ChatSummary chat,
  PublicKey friend,
) async {
  final l10n = AppLocalizations.of(context)!;
  final name = chat.name ?? l10n.defaultContactName;
  final deleteChat = await confirmWithOption(
    context,
    title: l10n.removeFriend,
    message: l10n.removeFriendMessage(name),
    action: l10n.remove,
    option: l10n.deleteChatToo,
  );
  if (deleteChat == null || !context.mounted) {
    return false;
  }
  _logger.i('Removing friend $name');
  final messenger = ScaffoldMessenger.of(context);
  final removed = await ref.write(
    context,
    (db) => db.addIntent(
      chat.ref.profile,
      UnwantFriend(pk: friend),
      deleteChat: deleteChat,
    ),
  );
  if (removed) {
    messenger.showSnackBar(SnackBar(content: Text(l10n.friendRemoved(name))));
  }
  return removed;
}
