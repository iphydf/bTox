import 'package:btox/attachments/attachments.dart';
import 'package:btox/background_service.dart';
import 'package:btox/db/database.dart';
import 'package:btox/l10n/generated/app_localizations.dart';
import 'package:btox/logger.dart';
import 'package:btox/messages/chat_command.dart';
import 'package:btox/models/chat_details.dart';
import 'package:btox/models/chat_view.dart';
import 'package:btox/models/content.dart';
import 'package:btox/models/crypto.dart';
import 'package:btox/pages/call_page.dart';
import 'package:btox/pages/chat_details_page.dart';
import 'package:btox/pages/forward_page.dart';
import 'package:btox/providers/attachments.dart';
import 'package:btox/providers/calls.dart';
import 'package:btox/providers/chats.dart';
import 'package:btox/providers/database.dart';
import 'package:btox/providers/drafts.dart';
import 'package:btox/providers/profiles.dart';
import 'package:btox/services/chat_channel.dart';
import 'package:btox/sync/setting.dart' show PictureEncoding;
import 'package:btox/widgets/chat_avatar.dart';
import 'package:btox/widgets/chat_item.dart';
import 'package:btox/widgets/copy_text.dart';
import 'package:btox/widgets/dates.dart';
import 'package:btox/widgets/load_failed.dart';
import 'package:btox/widgets/message_input.dart';
import 'package:flutter/material.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:toxcore/tox.dart';

const _logger = Logger(['ChatPage']);

final class ChatPage extends HookConsumerWidget {
  final ChatRef chat;
  final bool recentEmojis;

  const ChatPage({super.key, required this.chat, this.recentEmojis = true});

  static Route<void> route(ChatRef chat) => MaterialPageRoute(
    settings: RouteSettings(arguments: chat),
    builder: (_) => ChatPage(chat: chat),
  );

  /// Open [chat] above the chat list. If it is already open, leave it unchanged
  /// to preserve the current draft.
  static void open(NavigatorState navigator, ChatRef chat) {
    Route<dynamic>? top;
    navigator.popUntil((route) {
      top = route;
      return true;
    });
    if (top?.settings.arguments != chat) {
      navigator
        ..popUntil((route) => route.isFirst)
        ..push(route(chat));
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final draft = ref.watch(chatDraftProvider(chat));
    final messages = useScrollController();
    useEffect(() {
      reportOpenChat(chat);
      return () => reportOpenChat(null);
    }, [chat]);
    useOnAppLifecycleStateChange(
      (_, state) =>
          reportOpenChat(state == AppLifecycleState.resumed ? chat : null),
    );
    final summaryAsync = ref.watch(chatProvider(chat));
    final entriesAsync = ref.watch(chatEntriesProvider(chat));
    final selected = useState(const <EventId>{});
    final chosen = [
      for (final entry in entriesAsync.value ?? const <ChatEntry>[])
        if (selected.value.contains(entry.event)) entry,
    ];
    void unselect() => selected.value = const {};

    Future<void> forward(List<ChatEntry> entries) async {
      final messenger = ScaffoldMessenger.of(context);
      final l10n = AppLocalizations.of(context)!;
      final files = entries.any((e) => e.content is FileContent);
      // Read these now because the chat may close while picking.
      final opened = ref.read(databaseProvider.future);
      final directory = files
          ? ref.read(attachmentsDirectoryProvider.future)
          : null;
      final to = await Navigator.push(
        context,
        ForwardPage.route(chat.profile, files: files),
      );
      if (to == null) {
        return;
      }
      try {
        final database = await opened;
        for (final entry in entries) {
          switch (entry.content) {
            case final FileContent file:
              await database.addFileSend(
                to.profile,
                to.graph,
                await copyAttachment((await directory)!, file),
              );
            case final content:
              if (messageTextOf(content) case final text?) {
                await database.addSend(to.profile, to.graph, text);
              }
          }
        }
        messenger
          ..hideCurrentSnackBar()
          ..showSnackBar(
            SnackBar(content: Text(l10n.messagesForwarded(entries.length))),
          );
      } on Exception catch (e) {
        _logger.e('Failed to forward to ${to.graph}: $e');
        messenger.showSnackBar(SnackBar(content: Text(l10n.sendFailed)));
      }
    }

    final lifecycle = useAppLifecycleState();
    final newest = ref.watch(newestEventsProvider(chat));
    useEffect(
      () {
        if (lifecycle == null || lifecycle == AppLifecycleState.resumed) {
          for (final MapEntry(key: graph, value: upTo) in newest.entries) {
            _logger.unawaited(
              'mark the chat read',
              ref
                  .read(databaseProvider.future)
                  .then((db) => db.setRead(chat.profile, graph, upTo)),
            );
          }
        }
        return null;
      },
      // Compare entries by value because each rebuild creates a new map.
      [
        lifecycle,
        for (final MapEntry(:key, :value) in newest.entries) (key, value),
      ],
    );

    // Leaving the chat stops typing.
    final typing = useMemoized(() => TypingNotice(chat), [chat]);
    useEffect(
      () =>
          () => typing.typing(typing: false),
      [typing],
    );

    // Switch to the account for this chat (e.g. when opened from a
    // notification).
    useEffect(() {
      if (ref.read(currentProfileProvider)?.id != chat.profile) {
        _logger.unawaited(
          'switch to the account for this chat',
          ref
              .read(databaseProvider.future)
              .then(
                (db) => db.updateAppSettings(
                  AppSettingsCompanion(currentProfile: Value(chat.profile)),
                ),
              ),
        );
      }
      return null;
    }, [chat.profile]);

    String? selfName;
    if (chosen.isNotEmpty) {
      final profile = ref.watch(profileProvider(chat.profile)).value;
      selfName =
          ref.watch(chatDetailsProvider(chat)).value?.selfName ??
          (profile == null
              ? null
              : ref.watch(profileIdentityProvider(profile)).name);
    }

    return summaryAsync.when(
      data: (summary) => PopScope(
        canPop: chosen.isEmpty,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) {
            unselect();
          }
        },
        child: Scaffold(
          // The input widget handles spacing for the keyboard or an open panel.
          resizeToAvoidBottomInset: false,
          appBar: chosen.isNotEmpty
              ? AppBar(
                  leading: CloseButton(onPressed: unselect),
                  title: Text(
                    AppLocalizations.of(
                      context,
                    )!.messagesSelected(chosen.length),
                  ),
                  actions: [
                    IconButton(
                      icon: const Icon(Icons.forward_outlined),
                      tooltip: AppLocalizations.of(context)!.forward,
                      onPressed: chosen.every((e) => e.forwardable)
                          ? () {
                              unselect();
                              forward(chosen);
                            }
                          : null,
                    ),
                    IconButton(
                      icon: const Icon(Icons.copy),
                      tooltip: AppLocalizations.of(context)!.copy,
                      onPressed:
                          chosen.any((e) => messageTextOf(e.content) != null)
                          ? () {
                              _copy(
                                context,
                                chosen,
                                nameOf: (entry) =>
                                    (entry.mine
                                        ? selfName
                                        : entry.sender ?? summary.name) ??
                                    AppLocalizations.of(
                                      context,
                                    )!.defaultContactName,
                              );
                              unselect();
                            }
                          : null,
                    ),
                  ],
                )
              : AppBar(
                  title: Tooltip(
                    message: AppLocalizations.of(context)!.chatDetails,
                    child: InkWell(
                      onTap: () =>
                          Navigator.push(context, ChatDetailsPage.route(chat)),
                      child: Row(
                        children: [
                          if (MediaQuery.of(context).size.width > 150)
                            Padding(
                              padding: const EdgeInsets.only(right: 16),
                              child: ChatAvatar.of(
                                summary,
                                online: summary.online,
                              ),
                            ),
                          Expanded(
                            child: Text(
                              summary.name ??
                                  AppLocalizations.of(
                                    context,
                                  )!.defaultContactName,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  actions: [
                    if (summary.key case final PublicKey friend
                        when ref.watch(canCallProvider(chat.profile)))
                      for (final video in const [true, false])
                        IconButton(
                          icon: Icon(
                            video
                                ? Icons.videocam_outlined
                                : Icons.call_outlined,
                          ),
                          tooltip: video
                              ? AppLocalizations.of(context)!.videoCall
                              : AppLocalizations.of(context)!.voiceCall,
                          onPressed: summary.online == true
                              ? () => startCall(
                                  context,
                                  chat,
                                  friend,
                                  video: video,
                                )
                              : null,
                        ),
                  ],
                ),
          body: entriesAsync.when(
            data: (entries) => LayoutBuilder(
              builder: (context, constraints) => Column(
                children: [
                  Expanded(
                    child: _Messages(
                      chat: chat,
                      entries: entries,
                      draft: draft,
                      controller: messages,
                      selected: selected,
                      onForward: forward,
                      typing: summary.typing
                          ? summary.name ??
                                AppLocalizations.of(context)!.defaultContactName
                          : null,
                    ),
                  ),
                  if (summary.closed)
                    const _Closed()
                  else if (chosen.isNotEmpty)
                    const SafeArea(top: false, child: SizedBox.shrink())
                  else
                    // Allow the input to fill the entire height on short
                    // screens.
                    ConstrainedBox(
                      constraints: BoxConstraints(
                        maxHeight: constraints.maxHeight,
                      ),
                      child: _Input(
                        chat: chat,
                        files: summary.key is PublicKey,
                        draft: draft,
                        recentEmojis: recentEmojis,
                        typing: typing,
                        // Scroll to the bottom to show sent messages.
                        onSent: () {
                          if (messages.hasClients) {
                            messages.jumpTo(messages.position.minScrollExtent);
                          }
                        },
                      ),
                    ),
                ],
              ),
            ),
            loading: () => const Center(child: CircularProgressIndicator()),
            error: (_, _) => const LoadFailed(),
          ),
        ),
      ),
      loading: () =>
          const Scaffold(body: Center(child: CircularProgressIndicator())),
      error: (_, _) => const Scaffold(body: LoadFailed()),
    );
  }
}

void _copy(
  BuildContext context,
  List<ChatEntry> entries, {
  String Function(ChatEntry entry)? nameOf,
}) {
  final texts = [
    for (final entry in entries)
      if (messageTextOf(entry.content) case final text?) (entry, text),
  ];
  copyText(
    ScaffoldMessenger.of(context),
    [
      for (final (entry, text) in texts)
        nameOf != null && texts.length > 1 ? '${nameOf(entry)}: $text' : text,
    ].join('\n'),
    AppLocalizations.of(context)!.messagesCopied(texts.length),
  );
}

final class _Input extends ConsumerWidget {
  final ChatRef chat;
  // Whether file sending is enabled (friends only in Tox).
  final bool files;
  final ChatDraft draft;
  final bool recentEmojis;
  final TypingNotice typing;
  final void Function() onSent;

  const _Input({
    required this.chat,
    required this.files,
    required this.draft,
    required this.recentEmojis,
    required this.typing,
    required this.onSent,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final failed = AppLocalizations.of(context)!.sendFailed;
    // Capture the database future now because sending continues if the chat
    // closes.
    final opened = ref.watch(databaseProvider.future);
    // Only watch the member list when composing a private message.
    return ValueListenableBuilder(
      valueListenable: draft.privately,
      builder: (context, privately, _) => privately == null
          ? _input(context, ref, opened, failed)
          : Consumer(
              builder: (context, ref, _) => _input(
                context,
                ref,
                opened,
                failed,
                privately: privately,
                // Unknown while the home device isn't in session.
                members: ref.watch(chatDetailsProvider(chat)).value?.members,
              ),
            ),
    );
  }

  Widget _input(
    BuildContext context,
    WidgetRef ref,
    Future<Database> opened,
    String failed, {
    PublicKey? privately,
    List<ChatMember>? members,
  }) {
    final l10n = AppLocalizations.of(context)!;
    final messenger = ScaffoldMessenger.of(context);
    final name =
        members?.where((m) => m.pk == privately).firstOrNull?.name ??
        l10n.defaultContactName;
    // Don't send to everyone if the chosen member has left.
    final gone =
        privately != null &&
        members != null &&
        !members.any((m) => m.pk == privately);
    final input = MessageInput(
      profile: chat.profile,
      hintText: l10n.messageInput,
      draft: draft,
      recentEmojis: recentEmojis,
      files: files,
      picturesAsQoi:
          ref.watch(pictureFormatProvider(chat)) == PictureEncoding.qoi,
      onTyping: typing.typing,
      onSend: (content) async {
        if (gone) {
          messenger.showSnackBar(
            SnackBar(content: Text(l10n.privateRecipientLeft(name))),
          );
          return false;
        }
        try {
          final database = await opened;
          switch (content) {
            case final FileContent file:
              await database.addFileSend(chat.profile, chat.graph, file);
            case final content:
              if (messageTextOf(content) case final line?) {
                final (text, kind) = switch (ChatCommand.of(line)) {
                  Say(:final text) => (text, MessageType.normal),
                  Act(:final text) => (text, MessageType.action),
                };
                await database.addSend(
                  chat.profile,
                  chat.graph,
                  text,
                  privately: privately,
                  kind: kind,
                );
              }
          }
          onSent();
          return true;
        } on Exception catch (e) {
          _logger.e('Failed to send to ${chat.graph}: $e');
          messenger.showSnackBar(SnackBar(content: Text(failed)));
          return false;
        }
      },
    );
    // Return the input directly when not replying privately, because the emoji
    // picker uses the input position to choose its height.
    if (privately == null) {
      return input;
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        ListTile(
          dense: true,
          leading: const Icon(Icons.lock_outline),
          title: Text(l10n.privatelyTo(name)),
          trailing: IconButton(
            icon: const Icon(Icons.close),
            tooltip: l10n.messageEveryone,
            onPressed: () => draft.privately.value = null,
          ),
        ),
        input,
      ],
    );
  }
}

// Distance from the bottom (in logical pixels) treated as being at the bottom.
const _bottomSlack = 24.0;

/// Display chat entries with the newest at the bottom. Scrolling up stays in
/// place when new entries arrive below.
final class _Messages extends HookWidget {
  final ChatRef chat;
  final List<ChatEntry> entries;
  final ChatDraft draft;
  final ScrollController controller;
  final ValueNotifier<Set<EventId>> selected;
  final void Function(List<ChatEntry> entries) onForward;
  final String? typing;

  const _Messages({
    required this.chat,
    required this.entries,
    required this.draft,
    required this.controller,
    required this.selected,
    required this.onForward,
    this.typing,
  });

  @override
  Widget build(BuildContext context) {
    // The newest entry visible when last at the bottom. Newer entries appear
    // below this anchor without shifting earlier entries.
    final anchor = useRef<EventId?>(null);
    final reanchored = useState(0);
    final away = useState(false);
    bool atBottom(ScrollMetrics m) =>
        m.pixels <= m.minScrollExtent + _bottomSlack;
    // If the user scrolls within one screen of the oldest entry, request
    // earlier history. We reset once they scroll away, or when older entries
    // arrive.
    final asked = useRef<({EventId? oldest})?>(null);
    void readingBack(ScrollMetrics m) {
      final oldest = (oldest: entries.firstOrNull?.event);
      if (m.extentAfter >= m.viewportDimension) {
        asked.value = null;
      } else if (asked.value != oldest) {
        asked.value = oldest;
        wantEarlier(chat);
      }
    }

    var newest = entries.indexWhere((e) => e.event == anchor.value);
    if (newest == -1 ||
        !controller.hasClients ||
        atBottom(controller.position)) {
      newest = entries.length - 1;
      anchor.value = entries.lastOrNull?.event;
    }
    final waiting = entries.length - 1 - newest;
    final unseen = entries.skip(newest + 1).where((e) => !e.mine).length;

    final selecting = entries.any((e) => selected.value.contains(e.event));
    final shown = useMemoized(() => comingRuns(entries, newest + 1), [
      entries,
      newest,
    ]);

    Widget item(int i) {
      final entry = entries[i];
      if (shown[i] == 0) {
        return SizedBox.shrink(key: ValueKey(entry.event));
      }
      final day = localDay(entry.timestamp);
      return Column(
        key: ValueKey(entry.event),
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (i == 0 || localDay(entries[i - 1].timestamp) != day)
            ChatDay(day: day),
          if (shown[i] > 1)
            ChatComings(run: entries.sublist(i, i + shown[i]))
          else if (entry.notice)
            ChatNotice(entry: entry)
          else
            ChatItem(
              chat: chat,
              entry: entry,
              joinsAbove: i > 0 && inRun(entries[i - 1], entry),
              joinsBelow:
                  i + 1 < entries.length && inRun(entry, entries[i + 1]),
              selected: selecting ? selected.value.contains(entry.event) : null,
              onReply: () =>
                  draft.reply(entry.content, privately: entry.privately),
              onSelect: () =>
                  selected.value = selected.value.contains(entry.event)
                  ? ({...selected.value}..remove(entry.event))
                  : {...selected.value, entry.event},
              onForward: entry.forwardable ? () => onForward([entry]) : null,
              onCopy: messageTextOf(entry.content) == null
                  ? null
                  : () => _copy(context, [entry]),
            ),
        ],
      );
    }

    // Preserve per-message state (like swipe to reply) when new messages
    // arrive.
    int? indexOf(Key key, int? Function(int i) index) => switch (key) {
      ValueKey<EventId>(:final value) => switch (entries.indexWhere(
        (e) => e.event == value,
      )) {
        -1 => null,
        final i => index(i),
      },
      _ => null,
    };

    const center = ValueKey('newest');
    return Stack(
      children: [
        NotificationListener<ScrollMetricsNotification>(
          onNotification: (notification) {
            readingBack(notification.metrics);
            return false;
          },
          child: NotificationListener<ScrollNotification>(
            onNotification: (notification) {
              final metrics = notification.metrics;
              away.value = !atBottom(metrics);
              readingBack(metrics);
              // Once scrolled back to the bottom, release any queued messages
              // into the list.
              if (notification is ScrollEndNotification &&
                  anchor.value != entries.last.event &&
                  atBottom(metrics)) {
                anchor.value = entries.last.event;
                reanchored.value++;
                controller.jumpTo(0);
                away.value = false;
              }
              return false;
            },
            child: CustomScrollView(
              key: const Key('messages'),
              controller: controller,
              reverse: true,
              center: center,
              slivers: [
                SliverList(
                  delegate: SliverChildBuilderDelegate(
                    (context, j) => item(newest + 1 + j),
                    childCount: waiting,
                    findChildIndexCallback: (key) =>
                        indexOf(key, (i) => i > newest ? i - newest - 1 : null),
                  ),
                ),
                // Below the newest message.
                SliverToBoxAdapter(
                  key: center,
                  child: switch (typing) {
                    final name? => ChatTyping(name: name),
                    null => const SizedBox.shrink(),
                  },
                ),
                SliverList(
                  delegate: SliverChildBuilderDelegate(
                    (context, j) => item(newest - j),
                    childCount: newest + 1,
                    findChildIndexCallback: (key) =>
                        indexOf(key, (i) => i > newest ? null : newest - i),
                  ),
                ),
              ],
            ),
          ),
        ),
        if (away.value || waiting > 0)
          PositionedDirectional(
            end: 16,
            bottom: 16,
            child: Badge(
              isLabelVisible: unseen > 0,
              label: Text('$unseen'),
              child: FloatingActionButton.small(
                heroTag: null,
                tooltip: AppLocalizations.of(context)!.newestMessages,
                onPressed: () => controller.animateTo(
                  controller.position.minScrollExtent,
                  duration: const Duration(milliseconds: 300),
                  curve: Curves.easeOut,
                ),
                child: const Icon(Icons.keyboard_arrow_down),
              ),
            ),
          ),
      ],
    );
  }
}

/// In place of the input, where nothing can be sent any more.
final class _Closed extends StatelessWidget {
  const _Closed();

  @override
  Widget build(BuildContext context) => SafeArea(
    top: false,
    child: Padding(
      padding: const EdgeInsets.all(16),
      child: Text(
        AppLocalizations.of(context)!.chatClosed,
        textAlign: TextAlign.center,
        style: Theme.of(context).textTheme.bodyMedium?.copyWith(
          color: Theme.of(context).colorScheme.onSurfaceVariant,
        ),
      ),
    ),
  );
}
