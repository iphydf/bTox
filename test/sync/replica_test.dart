import 'dart:collection';
import 'dart:typed_data';

import 'package:btox/models/crypto.dart';
import 'package:btox/sync/event.dart';
import 'package:btox/sync/fact.dart';
import 'package:btox/sync/replica.dart';
import 'package:btox/sync/session.dart' as session;
import 'package:btox/sync/session_message.dart';
import 'package:btox/sync/store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:toxcore/tox_enums.dart';

final _home = PublicKey(Uint8List(32)..fillRange(0, 32, 1));
final _bob = PublicKey(Uint8List(32)..fillRange(0, 32, 2));
final _device = PublicKey(Uint8List(32)..fillRange(0, 32, 3));

final _account = GraphId.account(_home);
final _chat = GraphId.friend(_home, _bob);

/// Add an event to the home [store] after the current heads.
Uint8List _write(EventStore store, GraphId graph, EventContent content) {
  final (_, _, bytes) = store.author(
    graph,
    _home,
    DateTime.fromMillisecondsSinceEpoch(0),
    content,
  );
  store.insert(bytes);
  return bytes;
}

/// Up to [limit] ancestors of [before] in [graph], newest first, as the home
/// device answers History.
List<Uint8List> _history(
  EventStore home,
  GraphId graph,
  List<EventId> before,
  int limit,
) {
  final queue = SplayTreeSet<(int, EventId)>(
    (a, b) => a.$1 != b.$1 ? b.$1.compareTo(a.$1) : b.$2.compareTo(a.$2),
  );
  final seen = <EventId>{};
  void push(EventId id) {
    if (home[id] case final event? when seen.add(id)) {
      queue.add((event.rank, id));
    }
  }

  for (final id in before) {
    home[id]?.parents.forEach(push);
  }
  final found = <Uint8List>[];
  while (found.length < limit && queue.isNotEmpty) {
    final (_, id) = queue.first;
    queue.remove(queue.first);
    home[id]!.parents.forEach(push);
    if (home[id]!.graph == graph) {
      found.add(home.bytes(id)!);
    }
  }
  return found;
}

/// Run a session until neither side has more messages and return the number of
/// round trips. The [home] store answers requests and inserts incoming events.
int _converse(EventStore home, Replica replica, List<SessionMessage> start) {
  var toReplica = start;
  var rounds = 0;
  while (toReplica.isNotEmpty) {
    rounds++;
    final next = <SessionMessage>[];
    for (final message in toReplica) {
      for (final reply in replica.received(message).replies) {
        switch (reply) {
          case Events(:final events):
            events.forEach(home.insert);
          case History(:final graph, :final before, :final limit):
            next.addAll(session.batches(_history(home, graph, before, limit)));
          default:
            next.addAll(session.answer(home, reply));
        }
      }
    }
    toReplica = next;
  }
  return rounds;
}

void main() {
  test('goes by its nickname in chats that give it one', () {
    final home = EventStore();
    final group = GroupChatId(Uint8List(32));
    _write(
      home,
      _account,
      const FactContent(
        subject: Subject.account(),
        value: FactValue.name('Me'),
      ),
    );
    for (final value in [FactValue.joined(true), FactValue.selfName('iphy')]) {
      _write(
        home,
        _account,
        FactContent(subject: Subject.chat(GroupChat(group)), value: value),
      );
    }
    final replica = Replica(device: _device, home: _home);
    _converse(home, replica, [Replica.hello, session.summary(home)]);

    expect(replica.selfNameIn(GraphId.group(group)), 'iphy');
    expect(replica.selfNameIn(_chat), 'Me');
  });

  test('gets a long account in a few round trips', () {
    final home = EventStore();
    for (var i = 0; i < 1200; i++) {
      _write(
        home,
        _account,
        FactContent(subject: Subject.friend(_bob), value: FactValue.name('$i')),
      );
    }
    final replica = Replica(device: _device, home: _home);
    final rounds = _converse(home, replica, [
      Replica.hello,
      session.summary(home),
    ]);
    expect(replica.store.eventsIn(_account), hasLength(1200));
    expect(replica.state.friends[_bob]!.name, '1199');
    expect(rounds, lessThan(10));
  });

  test('reads a conversation back from its latest page, as far as it goes', () {
    final home = EventStore();
    _write(home, _account, WantFriend(pk: _bob));
    for (var i = 0; i < 120; i++) {
      _write(
        home,
        _chat,
        Received(
          sender: 'Bob',
          message: Uint8List.fromList([i]),
          kind: MessageType.normal,
        ),
      );
    }
    final replica = Replica(device: _device, home: _home);
    _converse(home, replica, [Replica.hello, session.summary(home)]);
    final held = [replica.store.eventsIn(_chat).length];
    for (
      var asked = replica.older(_chat);
      asked.isNotEmpty;
      asked = replica.older(_chat)
    ) {
      _converse(home, replica, [
        for (final message in asked)
          ...switch (message) {
            History(:final graph, :final before, :final limit) =>
              session.batches(_history(home, graph, before, limit)),
            _ => session.answer(home, message),
          },
      ]);
      held.add(replica.store.eventsIn(_chat).length);
    }
    // History should load the heads first, then one page at a time.
    expect(held, [1 + historyPage, 1 + 2 * historyPage, 120]);
    replica.offline();
    expect(replica.older(_chat), isEmpty);
  });
}
