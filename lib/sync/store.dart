import 'dart:math';
import 'dart:typed_data';

import 'package:btox/models/crypto.dart';
import 'package:btox/sync/event.dart';

/// Maximum encoded size of an event in bytes.
const maxEventBytes = 64 * 1024;

/// Exclusive upper bound on event ranks so adding 1 still fits exactly in a
/// double.
const maxRank = 1 << 53;

/// The result of [EventStore.insert].
sealed class Insertion {
  const Insertion();
}

/// An added event. It may have been there already.
final class Inserted extends Insertion {
  const Inserted(this.id, this.event);

  final EventId id;
  final SyncEvent event;
}

/// A rejection. [error] says what was wrong with the bytes.
final class Rejected extends Insertion {
  const Rejected(this.error);

  final FormatException error;
}

final class EventStore {
  final _events = <EventId, SyncEvent>{};
  // Original event bytes forwarded verbatim so every device computes the same
  // ID.
  final _bytes = <EventId, Uint8List>{};
  final _graphs = <GraphId, List<EventId>>{};
  final _heads = <GraphId, Set<EventId>>{};
  final _referenced = <GraphId, Set<EventId>>{};

  bool contains(EventId id) => _events.containsKey(id);

  SyncEvent? operator [](EventId id) => _events[id];

  Set<EventId> headsOf(GraphId graph) => _heads[graph] ?? const {};

  Iterable<GraphId> get graphs => _heads.keys;

  Uint8List? bytes(EventId id) => _bytes[id];

  /// Add the event in [bytes]. Rejects bytes that aren't an event, or are more
  /// than one may be.
  Insertion insert(Uint8List bytes) {
    if (bytes.length > maxEventBytes) {
      return const Rejected(FormatException('Too big for an event'));
    }
    final id = EventId.of(bytes);
    final known = _events[id];
    if (known != null) {
      return Inserted(id, known);
    }
    final SyncEvent event;
    try {
      event = SyncEvent.decode(bytes);
    } on FormatException catch (e) {
      return Rejected(e);
    }
    if (!_rankFits(event)) {
      return const Rejected(
        FormatException('Event rank does not follow parent ranks'),
      );
    }
    final heads = _heads.putIfAbsent(event.graph, () => {})
      ..removeAll(event.parents);
    final referenced = _referenced.putIfAbsent(event.graph, () => {});
    if (!referenced.contains(id)) {
      heads.add(id);
    }
    referenced.addAll(event.parents);
    _graphs.putIfAbsent(event.graph, () => []).add(id);
    _events[id] = event;
    _bytes[id] = bytes;
    return Inserted(id, event);
  }

  /// Verify that the event rank is 1 above the highest parent rank. We can only
  /// check stored parents because others may arrive later (history is paged
  /// newest first).
  bool _rankFits(SyncEvent event) {
    final known = [for (final parent in event.parents) ?_events[parent]?.rank];
    final fits =
        event.rank < maxRank &&
        switch (known.isEmpty ? null : known.reduce(max)) {
          null => true,
          final highest when known.length == event.parents.length =>
            event.rank == highest + 1,
          final highest => event.rank > highest,
        };
    return fits;
  }

  List<(EventId, SyncEvent)> eventsIn(GraphId graph) => eventsFrom(graph, 0);

  /// Return events in [graph] starting at [start] in insertion order.
  List<(EventId, SyncEvent)> eventsFrom(GraphId graph, int start) => [
    for (final id in (_graphs[graph] ?? const <EventId>[]).skip(start))
      (id, _events[id]!),
  ];

  int countIn(GraphId graph) => _graphs[graph]?.length ?? 0;

  void forget(GraphId graph) {
    for (final id in _graphs.remove(graph) ?? const <EventId>[]) {
      _events.remove(id);
      _bytes.remove(id);
    }
    _heads.remove(graph);
    _referenced.remove(graph);
  }

  /// Return the next rank after the current heads of [graph] (at least
  /// [minRank]).
  int nextRank(GraphId graph, {int minRank = 0}) => headsOf(
    graph,
  ).fold(minRank, (rank, id) => max(rank, _events[id]!.rank + 1));

  /// Create a new (unsaved) event by [author] in [graph] after the current
  /// heads, with rank at least [minRank].
  NewEvent author(
    GraphId graph,
    PublicKey author,
    DateTime time,
    EventContent content, {
    int minRank = 0,
  }) {
    final event = SyncEvent(
      graph: graph,
      author: author,
      parents: headsOf(graph).toList()..sort(),
      rank: nextRank(graph, minRank: minRank),
      time: time.millisecondsSinceEpoch,
      content: content,
    );
    final bytes = event.encode();
    return (EventId.of(bytes), event, bytes);
  }

  /// Return events in [graph] with missing local parents (either the end of
  /// local history or a gap).
  List<(EventId, SyncEvent)> frontier(GraphId graph) => [
    for (final (id, event) in eventsIn(graph))
      if (!event.parents.every(_events.containsKey)) (id, event),
  ];
}

/// In the order last-writer-wins rules apply them: by rank, then ID.
List<(EventId, SyncEvent)> rankOrder(Iterable<(EventId, SyncEvent)> events) =>
    events.toList()
      ..sort((a, b) => compareRanks((a.$2.rank, a.$1), (b.$2.rank, b.$1)));

int compareRanks((int, EventId) a, (int, EventId) b) {
  final rank = a.$1.compareTo(b.$1);
  return rank != 0 ? rank : a.$2.compareTo(b.$2);
}
