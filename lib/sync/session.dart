import 'dart:typed_data';

import 'package:btox/models/crypto.dart';
import 'package:btox/sync/session_message.dart';
import 'package:btox/sync/store.dart';

// Shared sync exchange run by both ends of a session. Each side sends a Summary
// and replies with Heads for differing graphs. It then requests missing heads
// with Want and serves Want from the local store. Only the home device answers
// History requests because a replica stores only recent conversation events and
// would return gaps.

const _maxWant = 64;
// Limit reply size so live events are not stuck behind big batches.
const _maxEventsBytes = 64 * 1024;

Summary summary(EventStore store) => Summary([
  for (final graph in store.graphs)
    (graph, HeadsDigest.of(store.headsOf(graph))),
]);

/// Return our heads for graphs where the peer differs or lacks the graph.
/// Graphs stored only by the peer arrive in a Heads reply to our Summary.
List<SessionMessage> headsFor(
  EventStore store,
  List<(GraphId, HeadsDigest)> theirs,
) {
  final digests = {for (final (graph, digest) in theirs) graph: digest};
  return [
    for (final graph in store.graphs)
      if (digests[graph] != HeadsDigest.of(store.headsOf(graph)))
        Heads(graph: graph, heads: store.headsOf(graph).toList()),
  ];
}

List<SessionMessage> want(Iterable<EventId> ids) {
  final wanted = ids.toList();
  return [
    for (var i = 0; i < wanted.length; i += _maxWant)
      Want(wanted.skip(i).take(_maxWant).toList()),
  ];
}

/// Pack encoded events into Events messages within the size limit.
List<SessionMessage> batches(Iterable<Uint8List> events) {
  final messages = <SessionMessage>[];
  var batch = <Uint8List>[];
  var size = 0;
  for (final bytes in events) {
    if (size + bytes.length > _maxEventsBytes && batch.isNotEmpty) {
      messages.add(Events(batch));
      batch = [];
      size = 0;
    }
    batch.add(bytes);
    size += bytes.length;
  }
  if (batch.isNotEmpty) {
    messages.add(Events(batch));
  }
  return messages;
}

/// Return replies for messages handled solely from the store. The caller
/// handles Events and other messages because it decides whether to accept them.
List<SessionMessage> answer(EventStore store, SessionMessage message) =>
    switch (message) {
      Summary(:final graphs) => headsFor(store, graphs),
      Heads(:final heads) => want(heads.where((h) => !store.contains(h))),
      Want(:final ids) => batches([
        for (final id in ids.take(_maxWant)) ?store.bytes(id),
      ]),
      _ => const [],
    };
