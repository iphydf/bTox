import 'package:btox/l10n/generated/app_localizations.dart';
import 'package:btox/models/chat_texts.dart';
import 'package:btox/models/chat_view.dart';
import 'package:btox/models/content.dart';
import 'package:btox/widgets/call_entry.dart';
import 'package:btox/widgets/chat_avatar.dart';
import 'package:btox/widgets/dates.dart';
import 'package:flutter/material.dart';

final class ChatListItem extends StatelessWidget {
  final ChatSummary chat;
  final void Function(ChatSummary) onTap;
  final void Function(ChatSummary)? onLongPress;

  const ChatListItem({
    super.key,
    required this.chat,
    required this.onTap,
    this.onLongPress,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = AppLocalizations.of(context)!;
    final name = chat.name ?? l10n.defaultContactName;
    final last = chat.last;
    final draft = chat.draft;
    final unread = chat.unread > 0;
    // A muted chat's unread messages show, but don't call for attention.
    final muted = chat.mute != null;
    final preview = switch ((chat.typing, draft, last)) {
      (false, final draft?, _) => _Preview(
        draft,
        label: TextSpan(
          text: '${l10n.draftLabel} ',
          style: TextStyle(color: theme.colorScheme.error),
        ),
      ),
      (false, _, final last?) => _Preview(
        last.happened == null
            ? last.content
            : TextContent(text: noticeText(l10n, last)),
        label: switch (last) {
          ChatEntry(notice: true) => null,
          ChatEntry(mine: true) => TextSpan(text: '${l10n.you}: '),
          ChatEntry(:final sender?) => TextSpan(text: '$sender: '),
          _ => null,
        },
        notice: last.notice,
      ),
      _ => switch (aboutText(l10n, chat)) {
        final about? => Text(
          about,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: chat.typing
              ? TextStyle(color: theme.colorScheme.primary)
              : null,
        ),
        null => null,
      },
    };
    return ListTile(
      leading: ChatAvatar.of(chat, online: chat.online),
      title: Row(
        spacing: 8,
        children: [
          Expanded(
            child: Text(
              name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: unread
                  ? const TextStyle(fontWeight: FontWeight.bold)
                  : null,
            ),
          ),
          if (muted)
            Icon(
              Icons.notifications_off_outlined,
              size: 16,
              color: theme.colorScheme.onSurfaceVariant,
            ),
          if (last != null)
            Text(
              recentText(context, last.timestamp),
              style: theme.textTheme.bodySmall?.copyWith(
                color: unread && !muted ? theme.colorScheme.primary : null,
              ),
            ),
        ],
      ),
      subtitle: preview == null
          ? null
          : Row(
              spacing: 8,
              children: [
                Expanded(child: preview),
                if (unread)
                  Badge(
                    label: Text('${chat.unread}'),
                    backgroundColor: muted
                        ? theme.colorScheme.outline
                        : theme.colorScheme.primary,
                    textColor: muted
                        ? theme.colorScheme.surface
                        : theme.colorScheme.onPrimary,
                  ),
              ],
            ),
      onTap: () => onTap(chat),
      onLongPress: switch (onLongPress) {
        final longPress? => () => longPress(chat),
        null => null,
      },
    );
  }
}

/// Preview of the latest chat entry or draft.
final class _Preview extends StatelessWidget {
  final Content content;
  // Optional prefix showing the sender or indicating a draft.
  final InlineSpan? label;
  final bool notice;

  const _Preview(this.content, {this.label, this.notice = false});

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    InlineSpan icon(IconData icon) => WidgetSpan(
      alignment: PlaceholderAlignment.middle,
      child: Padding(
        padding: const EdgeInsets.only(right: 4),
        child: Icon(icon, size: 16),
      ),
    );
    final (leading, text) = switch (content) {
      FileContent(:final name) => (icon(Icons.attach_file), name),
      LocationContent() => (icon(Icons.location_on), l10n.locationMessage),
      TextContent(:final text) => (null, text),
      final CallContent call => (icon(callIcon(call)), callText(l10n, call)),
    };
    return Text.rich(
      TextSpan(
        children: [
          ?label,
          ?leading,
          TextSpan(text: text),
        ],
      ),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: notice ? const TextStyle(fontStyle: FontStyle.italic) : null,
    );
  }
}
