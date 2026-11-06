import 'dart:convert';
import 'dart:typed_data';

import 'package:btox/l10n/generated/app_localizations.dart';
import 'package:btox/messages/message_text.dart';
import 'package:btox/models/chat_log.dart';
import 'package:btox/models/chat_texts.dart';
import 'package:btox/models/chat_view.dart';
import 'package:btox/models/content.dart';
import 'package:btox/models/crypto.dart';
import 'package:btox/models/persistence.dart' show FileState;
import 'package:btox/sync/event.dart';
import 'package:btox/sync/fact.dart';
import 'package:flutter/widgets.dart' show Locale;
import 'package:flutter_test/flutter_test.dart';
import 'package:toxcore/tox.dart';

final _home = PublicKey(Uint8List(32)..fillRange(0, 32, 1));
final _carol = PublicKey(Uint8List(32)..fillRange(0, 32, 3));
final _graph = GraphId.account(_home);

(EventId, SyncEvent) _event(
  int rank,
  int time,
  EventContent content, [
  List<EventId> parents = const [],
]) {
  final event = SyncEvent(
    graph: _graph,
    author: _home,
    parents: parents,
    rank: rank,
    time: time,
    content: content,
  );
  return (EventId.of(event.encode()), event);
}

Received _received(Uint8List message, {PublicKey? from}) => Received(
  from: from,
  sender: 'Bob',
  message: message,
  kind: MessageType.normal,
);

List<String> _texts(ChatLog log, List<(EventId, SyncEvent)> events) => [
  for (final entry in log.update(events)) (entry.content as TextContent).text,
];

void main() {
  test('ours says when it arrived', () {
    final send = _event(
      0,
      50,
      Send(sender: 'Me', message: utf8.encode('hi'), kind: MessageType.normal),
    );
    final [entry] = ChatLog(
      MessageTexts.plain,
    ).update([send, _event(1, 70, Delivered(intent: send.$1))]);
    expect(
      entry.delivered,
      DateTime.fromMillisecondsSinceEpoch(70, isUtc: true),
    );
  });

  test('shows events as they come like all at once', () {
    final send = _event(
      0,
      50,
      Send(sender: 'Me', message: utf8.encode('hi'), kind: MessageType.normal),
    );
    final events = [
      send,
      _event(1, 10, _received(utf8.encode('late clock')), [send.$1]),
      _event(1, 60, const Notice(text: 'Bob joined'), [send.$1]),
      _event(2, 70, Delivered(intent: send.$1)),
      _event(3, 80, _received(utf8.encode('newest'))),
      _event(3, 10, _received(utf8.encode('slow')), [send.$1]),
    ];
    final log = ChatLog(MessageTexts.plain);
    for (var i = 1; i <= events.length; i++) {
      final prefix = events.sublist(0, i);
      expect(log.update(prefix), ChatLog(MessageTexts.plain).update(prefix));
    }
    // ChatLog places later events using the effective time of earlier events.
    // These two tie at 50 and sort by event ID instead of timestamp.
    late List<(EventId, SyncEvent)> tied;
    for (var t = 20; ; t++) {
      tied = [
        for (final time in [t, t + 20])
          _event(4, time, _received(utf8.encode('tied')), [events[5].$1]),
      ];
      if (tied[0].$1.compareTo(tied[1].$1) > 0) {
        break;
      }
    }
    final later = [...events, ...tied];
    expect(log.update(later), ChatLog(MessageTexts.plain).update(later));

    // Test older history arriving later and removed events.
    final older = _event(0, 0, const Notice(text: 'older'));
    for (final next in [
      [older, ...events],
      events.sublist(1),
    ]) {
      expect(log.update(next), ChatLog(MessageTexts.plain).update(next));
    }
    expect(_texts(ChatLog(MessageTexts.plain), events), [
      'hi',
      'late clock',
      'Bob joined',
      'slow',
      'newest',
    ]);
  });

  test('shows what /me sends as an action', () {
    final [entry] = ChatLog(MessageTexts.plain).update([
      _event(
        0,
        50,
        Received(
          from: null,
          sender: 'Bob',
          message: utf8.encode('waves'),
          kind: MessageType.action,
        ),
      ),
    ]);
    expect(
      (entry.action, entry.content),
      (true, const TextContent(text: 'waves')),
    );
  });

  test('shows geo text as a location', () {
    final events = [_event(0, 0, _received(utf8.encode('geo:-33.9,18.4')))];
    expect(
      ChatLog(MessageTexts.plain).update(events).single.content,
      const LocationContent(latitude: -33.9, longitude: 18.4),
    );
  });

  test(
    'shows a zero byte, or in chats that hide it what follows as its size',
    () {
      final extra = Uint8List.fromList([...utf8.encode('hi'), 0, 7, 0xff, 0]);
      final events = [
        _event(0, 0, _received(extra)),
        _event(
          1,
          1,
          Send(sender: 'Me', message: extra, kind: MessageType.normal),
        ),
      ];
      expect(_texts(ChatLog(MessageTexts.plain), events), [
        'hi\\0\u0007\ufffd\\0',
        'hi\\0\u0007\ufffd\\0',
      ]);
      expect(_texts(ChatLog(MessageTexts({_graph})), events), [
        'hi\\0[5 bytes]',
        'hi\\0[5 bytes]',
      ]);
    },
  );

  test('shows how far files offered to the home device got', () {
    FileState? stateOf(List<(EventId, SyncEvent)> events) =>
        ChatLog(MessageTexts.plain).update(events).single.file?.state;
    final offer = _event(
      0,
      0,
      const FileStarted(
        sender: 'Bob',
        name: 'cat.png',
        size: 3,
        incoming: true,
      ),
    );
    (EventId, SyncEvent) answer(int rank, {required bool accepted}) => _event(
      rank,
      rank,
      FileAnswered(file: offer.$1, accepted: accepted),
      [offer.$1],
    );
    final done = _event(1, 1, FileEnded(file: offer.$1, ok: true), [offer.$1]);

    expect(stateOf([offer]), FileState.offered);
    expect(stateOf([offer, answer(1, accepted: true)]), FileState.active);
    expect(stateOf([offer, answer(1, accepted: false)]), FileState.cancelled);
    // An answer after it ended changes nothing.
    expect(stateOf([offer, done, answer(2, accepted: false)]), FileState.done);
  });

  test('shows what the home refused, and why', () {
    final send = _event(
      0,
      0,
      Send(sender: 'Me', message: utf8.encode('hi'), kind: MessageType.normal),
    );
    final file = _event(
      1,
      1,
      const FileStarted(
        sender: 'Me',
        name: 'cat.png',
        size: 3,
        incoming: false,
      ),
    );
    (EventId, SyncEvent) refused(int rank, EventId event, String reason) =>
        _event(rank, rank, Refused(event: event, reason: reason), [event]);
    final entries = ChatLog(MessageTexts.plain).update([
      send,
      file,
      refused(2, send.$1, "The home isn't in that chat now"),
      refused(3, file.$1, "This home can't send files to groups yet"),
    ]);
    expect(entries[0].state, ChatContentState.failed);
    expect(entries[1].file?.state, FileState.cancelled);
    expect(
      [
        for (final entry in entries)
          if (entry.notice) (entry.content as TextContent).text,
      ],
      [
        "The home isn't in that chat now",
        "This home can't send files to groups yet",
      ],
    );
  });

  test('shows a call as it went', () {
    final call = _event(
      0,
      0,
      const Call(sender: 'Bob', incoming: true, video: false),
    );
    CallContent shown(List<(EventId, SyncEvent)> events) =>
        ChatLog(MessageTexts.plain).update(events).single.content
            as CallContent;

    expect(shown([call]), const CallContent(incoming: true));
    final answered = _event(
      1,
      1,
      CallEnded(call: call.$1, duration: const Duration(seconds: 151)),
      [call.$1],
    );
    expect(shown([call, answered]).duration, const Duration(seconds: 151));
    final missed = _event(1, 1, CallEnded(call: call.$1), [call.$1]);
    expect(shown([call, missed]).missed, isTrue);
    final declined = _event(1, 1, CallEnded(call: call.$1, declined: true), [
      call.$1,
    ]);
    expect(shown([call, declined]).missed, isFalse);
  });

  test('words what happened in a chat in the reader\'s language', () {
    final events = [
      _event(0, 10, PeerJoined(peer: _carol, name: 'Carol')),
      _event(1, 20, Moderated(name: 'Bob', peer: _carol, peerName: 'Carol')),
      _event(
        2,
        30,
        Moderated(name: '', peerName: 'Carol', role: Role.moderator),
      ),
      // Peer with an empty name should fall back to a key prefix.
      _event(3, 40, PeerLeft(peer: _carol, name: '')),
    ];
    final entries = ChatLog(MessageTexts.plain).update(events);
    expect(entries.every((e) => e.notice), isTrue);
    expect(
      [
        for (final e in entries)
          noticeText(lookupAppLocalizations(const Locale('en')), e),
      ],
      [
        'Carol joined',
        'Bob removed Carol',
        'Carol is now a moderator',
        '${_carol.toJson().substring(0, 8)} left',
      ],
    );
    expect(
      noticeText(lookupAppLocalizations(const Locale('de')), entries[1]),
      'Bob hat Carol entfernt',
    );
  });
}
