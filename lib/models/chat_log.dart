import 'package:btox/messages/message_text.dart';
import 'package:btox/models/chat_view.dart';
import 'package:btox/models/content.dart';
import 'package:btox/models/crypto.dart';
import 'package:btox/models/persistence.dart' show FileState;
import 'package:btox/sync/event.dart';
import 'package:btox/sync/setting.dart';
import 'package:toxcore/tox.dart';

/// Whether [content] is someone else's message or file, which counts as
/// unread until read and notifies.
bool isIncoming(EventContent content) => switch (content) {
  Received() || ReceivedPrivately() || FileStarted(incoming: true) => true,
  _ => false,
};

/// A message shown in a chat notification. [sender] is only set when it differs
/// from the chat friend (e.g. in groups).
typedef NotifiedMessage = ({String? sender, String text, DateTime time});

/// Return whether [text] contains any of [names] as a whole word
/// (case-insensitive).
bool mentions(String text, Iterable<String> names) => names.any(
  (name) =>
      name.isNotEmpty &&
      RegExp(
        '(?<![\\p{L}\\p{N}_])${RegExp.escape(name)}(?![\\p{L}\\p{N}_])',
        caseSensitive: false,
        unicode: true,
      ).hasMatch(text),
);

/// Of [messages], those that notify at [now] in a chat [mute] mutes: all
/// where it doesn't hold, else those naming one of [names] where it lets
/// mentions through.
List<NotifiedMessage> notifying(
  List<NotifiedMessage> messages,
  Mute? mute,
  DateTime now,
  Iterable<String> names,
) => switch (mute) {
  final mute? when mute.holdsAt(now) =>
    mute.mentions
        ? [
            for (final message in messages)
              if (mentions(message.text, names)) message,
          ]
        : const [],
  _ => messages,
};

/// Build the notification text for incoming [content] in [chat] (excluding the
/// sender name).
String notificationText(
  EventContent content,
  GraphId chat,
  MessageTexts texts,
) => switch (content) {
  Received(:final message) ||
  ReceivedPrivately(:final message) => texts.read(message, chat),
  FileStarted(:final name) => '📎 $name',
  _ => '',
};

typedef _Placed = ({EventId id, SyncEvent event, int time});

/// Maintains chat entries from events ordered by rank, effective time, and ID.
/// An event always has an effective time at least as late as its parents (so a
/// fast parent clock cannot place it earlier in history). Events after the last
/// displayed entry are appended; any other change rebuilds the list.
final class ChatLog {
  final MessageTexts _texts;
  final _effective = <EventId, int>{};
  final _index = <EventId, int>{};
  var _entries = <ChatEntry>[];
  var _shown = const <ChatEntry>[];
  _Placed? _last;

  /// Whether the chat is a group or a conference. Their files have no receipts.
  final bool group;

  ChatLog(this._texts, {this.group = false});

  List<ChatEntry> update(List<(EventId, SyncEvent)> events) {
    final fresh = [
      for (final e in events)
        if (!_effective.containsKey(e.$1)) e,
    ];
    var placed = _place(fresh);
    final last = _last;
    if (events.length != _effective.length + fresh.length ||
        (last != null &&
            placed.isNotEmpty &&
            _compare(placed.first, last) < 0)) {
      _effective.clear();
      _index.clear();
      _entries = [];
      _last = null;
      placed = _place(events);
    } else if (placed.isEmpty) {
      return _shown;
    }
    for (final p in placed) {
      _effective[p.id] = p.time;
      _add(p.id, p.event);
    }
    _last = placed.lastOrNull;
    return _shown = List.unmodifiable(_entries);
  }

  List<_Placed> _place(List<(EventId, SyncEvent)> events) {
    final byRank = events.toList()
      ..sort((a, b) {
        final rank = a.$2.rank.compareTo(b.$2.rank);
        return rank != 0 ? rank : a.$1.compareTo(b.$1);
      });
    final times = <EventId, int>{};
    final placed = <_Placed>[];
    for (final (id, event) in byRank) {
      var time = event.time;
      for (final parent in event.parents) {
        if ((times[parent] ?? _effective[parent]) case final t? when t > time) {
          time = t;
        }
      }
      times[id] = time;
      placed.add((id: id, event: event, time: time));
    }
    return placed..sort(_compare);
  }

  static int _compare(_Placed a, _Placed b) {
    final rank = a.event.rank.compareTo(b.event.rank);
    if (rank != 0) {
      return rank;
    }
    final time = a.time.compareTo(b.time);
    return time != 0 ? time : a.id.compareTo(b.id);
  }

  void _add(EventId id, SyncEvent event) {
    final entry = entryOf(id, event, _texts);
    if (entry != null) {
      _index[id] = _entries.length;
      _entries.add(entry);
    }
    void update(EventId target, ChatEntry Function(ChatEntry) change) {
      if (_index[target] case final i?) {
        _entries[i] = change(_entries[i]);
      }
    }

    switch (event.content) {
      case Sent(:final intent):
        update(intent, (e) => e.copyWith(state: ChatContentState.sent));
      case Delivered(:final intent):
        update(
          intent,
          (e) => e.copyWith(
            state: ChatContentState.delivered,
            delivered: _timeOf(event),
          ),
        );
      case FileEnded(:final file, :final ok, :final blob):
        update(
          file,
          (e) => e.copyWith(
            delivered: ok && e.mine && !group ? _timeOf(event) : null,
            file: FileProgress(
              state: ok ? FileState.done : FileState.cancelled,
              blob: blob,
            ),
          ),
        );
      case final CallEnded end:
        update(end.call, (e) => endedAs(e, end));
      case Refused(:final event):
        update(
          event,
          (e) => e.file == null
              ? e.copyWith(state: ChatContentState.failed)
              : e.copyWith(file: FileProgress(state: FileState.cancelled)),
        );
      case FileAnswered(:final file, :final accepted):
        update(
          file,
          (e) => e.file?.state == FileState.offered
              ? e.copyWith(
                  file: FileProgress(
                    state: accepted ? FileState.active : FileState.cancelled,
                  ),
                )
              : e,
        );
      default:
        break;
    }
  }
}

ChatEntry endedAs(ChatEntry entry, CallEnded end) => switch (entry.content) {
  final CallContent content => entry.copyWith(
    content: content.copyWith(
      ended: true,
      duration: end.duration,
      declined: end.declined,
    ),
  ),
  _ => entry,
};

bool _isAction(MessageType kind) => kind == MessageType.action;

DateTime _timeOf(SyncEvent event) =>
    DateTime.fromMillisecondsSinceEpoch(event.time, isUtc: true);

/// Convert a sync [event] into a [ChatEntry] using [texts] to format messages,
/// or return null if the event is not shown in the chat.
ChatEntry? entryOf(EventId id, SyncEvent event, MessageTexts texts) {
  final timestamp = _timeOf(event);
  return switch (event.content) {
    // Only group senders have keys. In friend chats it's the friend.
    Received(:final from, :final sender, :final message, :final kind) =>
      ChatEntry(
        event: id,
        sender: from == null ? null : sender,
        from: from,
        mine: false,
        action: _isAction(kind),
        content: contentOfMessage(texts.read(message, event.graph)),
        timestamp: timestamp,
      ),
    Send(:final message, :final kind) => ChatEntry(
      event: id,
      mine: true,
      action: _isAction(kind),
      content: contentOfMessage(texts.read(message, event.graph)),
      timestamp: timestamp,
      state: ChatContentState.pending,
    ),
    ReceivedPrivately(
      :final from,
      :final sender,
      :final message,
      :final kind,
    ) =>
      ChatEntry(
        event: id,
        sender: sender,
        from: from,
        privately: from,
        mine: false,
        action: _isAction(kind),
        content: contentOfMessage(texts.read(message, event.graph)),
        timestamp: timestamp,
      ),
    SendPrivately(:final to, :final message, :final kind) => ChatEntry(
      event: id,
      privately: to,
      mine: true,
      action: _isAction(kind),
      content: contentOfMessage(texts.read(message, event.graph)),
      timestamp: timestamp,
      state: ChatContentState.pending,
    ),
    Notice(:final text) || Refused(reason: final text) => ChatEntry(
      event: id,
      mine: false,
      notice: true,
      content: TextContent(text: text),
      timestamp: timestamp,
    ),
    PeerJoined() ||
    PeerLeft() ||
    PeerRenamed() ||
    TopicSet() ||
    TitleSet() ||
    Moderated() => ChatEntry(
      event: id,
      mine: false,
      notice: true,
      content: const TextContent(text: ''),
      happened: event.content,
      timestamp: timestamp,
    ),
    Call(:final incoming, :final video) => ChatEntry(
      event: id,
      mine: !incoming,
      notice: true,
      content: CallContent(incoming: incoming, video: video),
      timestamp: timestamp,
    ),
    FileStarted(:final name, :final size, :final incoming) => ChatEntry(
      event: id,
      mine: !incoming,
      content: FileContent(name: name, size: size),
      timestamp: timestamp,
      file: FileProgress(state: incoming ? FileState.offered : null),
    ),
    _ => null,
  };
}
