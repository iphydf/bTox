import 'package:btox/l10n/generated/app_localizations.dart';
import 'package:btox/models/chat_view.dart';
import 'package:btox/models/crypto.dart';
import 'package:btox/sync/event.dart';
import 'package:btox/sync/setting.dart';
import 'package:btox/widgets/database_write.dart';
import 'package:btox/widgets/dates.dart';
import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

/// Prompt for a mute duration for [chat] and mute it. In groups, also ask
/// whether messages naming the account still notify.
Future<void> muteChat(
  BuildContext context,
  WidgetRef ref,
  ChatSummary chat,
) async {
  final picked = await showDialog<(Duration?, bool)>(
    context: context,
    builder: (context) => _MuteDialog(group: chat.key is! PublicKey),
  );
  if (picked case (final duration, final mentions)) {
    if (context.mounted) {
      await _mute(
        context,
        ref,
        chat.ref,
        until: duration == null ? null : clock.now().add(duration),
        mentions: mentions,
      );
    }
  }
}

Future<void> _mute(
  BuildContext context,
  WidgetRef ref,
  ChatRef chat, {
  required DateTime? until,
  required bool mentions,
}) => ref.write(
  context,
  (db) => db.addIntent(
    chat.profile,
    SettingContent(
      scope: Scope.conversation(chat.graph),
      setting: Kept(Setting.mute(until: until, mentions: mentions)),
    ),
  ),
);

Future<void> unmuteChat(BuildContext context, WidgetRef ref, ChatRef chat) =>
    ref.write(
      context,
      (db) => db.addIntent(
        chat.profile,
        ClearSetting(
          scope: Scope.conversation(chat.graph),
          kind: Setting.muteKind,
        ),
      ),
    );

/// Format when [mute] ends: the time today, the weekday and time this week, or
/// the date and time.
String mutedText(BuildContext context, Mute mute) {
  final l10n = AppLocalizations.of(context)!;
  final until = mute.until;
  if (until == null) {
    return l10n.mutedAlways;
  }
  final day = localDay(until);
  final time = timeText(context, until);
  return l10n.mutedUntil(
    DateUtils.isSameDay(day, localDay(clock.now()))
        ? time
        : l10n.dayAndTime(nearDayText(context, day), time),
  );
}

/// Mute settings for the details page of [chat].
final class MuteTile extends ConsumerWidget {
  final ChatSummary chat;

  const MuteTile({super.key, required this.chat});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    final mute = chat.mute;
    return Column(
      children: [
        SwitchListTile(
          secondary: const Icon(Icons.notifications_off_outlined),
          title: Text(l10n.muteChat),
          subtitle: mute == null ? null : Text(mutedText(context, mute)),
          value: mute != null,
          onChanged: (on) => on
              ? muteChat(context, ref, chat)
              : unmuteChat(context, ref, chat.ref),
        ),
        if (mute != null && chat.key is! PublicKey)
          SwitchListTile(
            secondary: const Icon(Icons.alternate_email),
            title: Text(l10n.notifyMentions),
            value: mute.mentions,
            onChanged: (mentions) => _mute(
              context,
              ref,
              chat.ref,
              until: mute.until,
              mentions: mentions,
            ),
          ),
      ],
    );
  }
}

final class _MuteDialog extends HookWidget {
  final bool group;

  const _MuteDialog({required this.group});

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final mentions = useState(true);
    return SimpleDialog(
      title: Text(l10n.muteChat),
      children: [
        if (group)
          CheckboxListTile(
            value: mentions.value,
            onChanged: (value) => mentions.value = value ?? true,
            title: Text(l10n.notifyMentions),
          ),
        for (final (duration, label) in [
          (const Duration(hours: 1), l10n.muteForAnHour),
          (const Duration(hours: 8), l10n.muteForEightHours),
          (const Duration(days: 7), l10n.muteForAWeek),
          (null, l10n.muteAlways),
        ])
          ListTile(
            title: Text(label),
            onTap: () =>
                Navigator.pop(context, (duration, group && mentions.value)),
          ),
      ],
    );
  }
}
