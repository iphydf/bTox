import 'dart:math';
import 'dart:typed_data';

import 'package:btox/logger.dart';
import 'package:btox/models/crypto.dart';
import 'package:btox/sync/account.dart';
import 'package:btox/sync/event.dart';
import 'package:btox/sync/session.dart' as session;
import 'package:btox/sync/session_message.dart';
import 'package:btox/sync/store.dart';
import 'package:toxcore/bytes.dart';

const _logger = Logger(['Replica']);

/// Initial number of recent events a replica requests per conversation.
const historyPage = 50;

/// Maximum events returned in a History response (limited by the home device).
const maxHistory = 500;

/// Local copy of an account synced from the home device. It only computes
/// decisions; the caller handles storage and sending.
final class Replica {
  final PublicKey device;
  final PublicKey home;
  final GraphId account;
  final store = EventStore();
  var _session = false;
  // Track conversations we already requested the latest page for in this
  // session.
  final _paged = <GraphId>{};
  // The home device is still answering about these graphs. Each has the
  // event that ends its answers.
  final _asking = <GraphId, EventId>{};
  // Events we already requested ancestor history for in this session.
  final _below = <EventId>{};
  // Missing parent IDs already requested in this session.
  final _wanted = <EventId>{};
  // The digest of each graph in the Summary we sent this session.
  final _sent = <GraphId, HeadsDigest>{};
  // The graphs and heads we still lack after the Summary from the home. A
  // graph leaves once the home sends Heads for it, a head once we hold it.
  ({Set<GraphId> graphs, Set<EventId> heads})? _behind;
  final _fold = AccountFold();
  AccountState? _state;
  // Map from conversation graph ID to friend public key.
  Map<GraphId, PublicKey>? _friends;
  // Monotonic read-up-to marks per graph, preserved across reconnects.
  final readMarks = <GraphId, (int, EventId)>{};

  /// Advance the read mark for [graph] and return a Read message if in a session.
  List<SessionMessage> markRead(GraphId graph, int rank, EventId event) {
    final advanced = session.mergeRead([(graph, rank, event)], readMarks);
    return _session && advanced.isNotEmpty
        ? session.readBatches(advanced)
        : const [];
  }

  Replica({required this.device, required this.home})
    : account = GraphId.account(home);

  static const hello = Hello(features: Features.accountSync);

  bool get inSession => _session;

  /// Whether this device has all that the home had at session start and no
  /// request is open.
  bool get caughtUp => switch (_behind) {
    (:final graphs, :final heads) =>
      _session && _asking.isEmpty && graphs.isEmpty && heads.isEmpty,
    null => false,
  };

  AccountState get state => _state ??= _fold.update(store.eventsIn(account));

  Map<GraphId, PublicKey> get _friendIn => _friends ??= {
    for (final pk in state.friends.keys) GraphId.friend(home, pk): pk,
  };

  void _accountChanged() {
    _state = null;
    _friends = null;
  }

  /// Adds an event this device saved before.
  Insertion load(Uint8List bytes) {
    final insertion = store.insert(bytes);
    if (insertion case Inserted(:final event) when event.graph == account) {
      _accountChanged();
    }
    return insertion;
  }

  /// Timestamp when the home device paired this device (using the home clock).
  int? get pairedAt {
    int? earliest;
    for (final (_, event) in store.eventsIn(account)) {
      if (event.content case WantFriend(:final pk) when pk == device) {
        earliest = min(earliest ?? event.time, event.time);
      }
    }
    return earliest;
  }

  String? nameOf(GraphId graph) => switch (_friendIn[graph]) {
    final pk? => state.friends[pk]!.name,
    null => _chatOf(graph)?.name,
  };

  /// Whether the home device accepts events from this device in [graph] (either
  /// a wanted friend conversation or a joined chat).
  bool canWrite(GraphId graph) =>
      (state.friends[_friendIn[graph]]?.wanted ?? false) ||
      (_chatOf(graph)?.joined ?? false);

  String? selfNameIn(GraphId graph) => _chatOf(graph)?.selfName ?? state.name;

  /// Return the chat for [graph] (null if none).
  ChatId? chatIn(GraphId graph) =>
      state.chats.keys.where((chat) => chat.graph == graph).firstOrNull;

  AccountChat? _chatOf(GraphId graph) => state.chats[chatIn(graph)];

  void offline() {
    _session = false;
    _forget();
  }

  /// Forgets what was asked of the home device. A new session starts with
  /// this.
  void _forget() {
    _paged.clear();
    _asking.clear();
    _below.clear();
    _wanted.clear();
    _sent.clear();
    _behind = null;
  }

  /// Handle a message from the home device and return any replies plus events
  /// added to [store]. The replies confirm the added events, so send them only
  /// after saving the events.
  ({List<SessionMessage> replies, List<NewEvent> added}) received(
    SessionMessage message,
  ) {
    if (message case Hello(:final features)) {
      _session = features.contains(Features.accountSync);
      _forget();
      if (!_session) {
        return (replies: const [], added: const []);
      }
      // Re-check for gaps left over from a previous interrupted sync. This is
      // needed because we might already have the latest heads, so nothing else
      // would trigger a history fetch.
      final graphs = store.graphs.toList()
        ..sort((a, b) => compareBytes(a.bytes, b.bytes));
      final summary = session.summary(store);
      _sent.addEntries([
        for (final (graph, digest) in summary.graphs) MapEntry(graph, digest),
      ]);
      final marks = [
        for (final entry in readMarks.entries)
          (entry.key, entry.value.$1, entry.value.$2),
      ]..sort((a, b) => compareBytes(a.$1.bytes, b.$1.bytes));
      return (
        replies: [
          summary,
          ...session.readBatches(marks),
          for (final graph in graphs) ..._next(graph, false),
        ],
        added: const [],
      );
    }
    if (!_session) {
      return (replies: const [], added: const []);
    }
    switch (message) {
      case Events(:final events):
        return _add(events);
      case ReadMarks(:final marks):
        session.mergeRead(marks, readMarks);
        return (replies: const [], added: const []);
      case Summary(:final graphs):
        // The home answers our Summary with Heads for graphs that differ.
        _behind = (
          graphs: {
            for (final (graph, digest) in graphs)
              if (_sent[graph] != digest) graph,
          },
          heads: {},
        );
      case Heads(:final graph, :final heads):
        if (_behind case final behind?) {
          behind.graphs.remove(graph);
          behind.heads.addAll(heads.where((head) => !store.contains(head)));
        }
      default:
    }
    return (replies: session.answer(store, message), added: const []);
  }

  /// Create a new event from this device after the current heads. Pass it to
  /// [written] after saving.
  NewEvent author(GraphId graph, DateTime time, EventContent content) =>
      store.author(graph, device, time, content);

  /// Record a locally written event and return messages for the home device.
  /// Outside a session this returns nothing because the next summary catches
  /// up.
  List<SessionMessage> written(NewEvent event) {
    store.insert(event.$3);
    if (event.$2.graph == account) {
      _accountChanged();
    }
    return _session ? session.batches([event.$3]) : const [];
  }

  /// Asks for the page before the oldest events held of [graph]'s
  /// conversation. Its answer comes as Events. Nothing outside a session,
  /// once all of it is here, or while the home device is still answering
  /// about the conversation. Also nothing if the last page asked for brought
  /// no older events.
  List<SessionMessage> older(GraphId graph) {
    final before = [for (final (id, _) in store.frontier(graph)) id];
    if (!_session ||
        _asking.containsKey(graph) ||
        before.every(_below.contains)) {
      return const [];
    }
    return _history(graph, before, historyPage);
  }

  /// Asks for the ancestors of [before].
  List<SessionMessage> _history(
    GraphId graph,
    List<EventId> before,
    int limit,
  ) {
    _below.addAll(before);
    return _ask(graph, before, [
      History(graph: graph, before: before, limit: limit),
    ]);
  }

  /// Send sync requests [messages] for [events] on [graph]. The home device
  /// responds in order, so we request the newest known event last as a
  /// sentinel: once it arrives, all earlier responses are complete. Until then
  /// we pause further requests for this graph.
  List<SessionMessage> _ask(
    GraphId graph,
    List<EventId> events,
    List<SessionMessage> messages,
  ) {
    (int, EventId)? newest;
    for (final id in events) {
      final rank = store[id]?.rank;
      if (rank != null &&
          (newest == null ||
              rank > newest.$1 ||
              rank == newest.$1 && id.compareTo(newest.$2) > 0)) {
        newest = (rank, id);
      }
    }
    if (newest == null) {
      return const [];
    }
    _asking[graph] = newest.$2;
    return [
      ...messages,
      Want([newest.$2]),
    ];
  }

  ({List<SessionMessage> replies, List<NewEvent> added}) _add(
    List<Uint8List> events,
  ) {
    final added = <NewEvent>[];
    // The graphs of what came, also of events held already.
    final came = <GraphId>{};
    for (final bytes in events) {
      if (store[EventId.of(bytes)] case final held?) {
        came.add(held.graph);
        continue;
      }
      switch (store.insert(bytes)) {
        case Inserted(:final id, :final event):
          added.add((id, event, bytes));
          came.add(event.graph);
        case Rejected(:final error):
          _logger.w('Dropped an unreadable event: $error');
      }
    }
    final ended = {for (final bytes in events) EventId.of(bytes)};
    _asking.removeWhere((_, end) => ended.contains(end));
    _behind?.heads.removeWhere(store.contains);
    final replies = <SessionMessage>[];
    for (final graph in came) {
      final grew = added.any((e) => e.$2.graph == graph);
      if (grew && graph == account) {
        _accountChanged();
      }
      // Heads confirm the events to the home. It doesn't push confirmed events.
      replies
        ..add(Heads(graph: graph, heads: store.headsOf(graph).toList()))
        ..addAll(_next(graph, grew));
    }
    return (replies: replies, added: added);
  }

  /// Decide which sync messages to send next after receiving events for
  /// [graph].
  ///
  /// If an event has none of its parents in our store, we request a History
  /// walk from those parents (once). If some parents are already stored
  /// locally, a History walk would resend events we already have, so we request
  /// those missing parents by ID first, along with any parents that a History
  /// response did not return.
  List<SessionMessage> _next(GraphId graph, bool grew) {
    if (_asking.containsKey(graph)) {
      return const [];
    }
    final gap = _gap(graph);
    if (gap == null) {
      return grew &&
              graph != account &&
              !_sent.containsKey(graph) &&
              store.frontier(graph).isNotEmpty &&
              _paged.add(graph)
          ? _history(graph, store.headsOf(graph).toList(), historyPage)
          : const [];
    }
    List<EventId> lacks(EventId id) => [
      for (final parent in store[id]!.parents)
        if (!store.contains(parent)) parent,
    ];
    bool fresh(EventId id) =>
        !store[id]!.parents.any(store.contains) && !_below.contains(id);
    final byId = [
      for (final id in gap)
        if (!fresh(id) && lacks(id).any((p) => !_wanted.contains(p))) id,
    ];
    final parents = {
      for (final id in byId)
        for (final parent in lacks(id))
          if (!_wanted.contains(parent)) parent,
    };
    if (parents.isEmpty) {
      final freshIds = gap.where(fresh).toList();
      final newRanks = [for (final id in freshIds) ?store[id]?.rank];
      var limit = maxHistory;
      if (newRanks.isNotEmpty) {
        final minNew = newRanks.reduce(min);
        final maxNew = newRanks.reduce(max);
        final belowRanks = [
          for (final h in store.headsOf(graph))
            if (store[h]?.rank case final r? when r < minNew) r,
        ];
        if (belowRanks.isNotEmpty) {
          final maxBelow = belowRanks.reduce(max);
          if (maxNew > maxBelow + 1) {
            limit = min(maxHistory, maxNew - maxBelow - 1);
          }
        }
      }
      return _history(graph, freshIds, limit);
    }
    _wanted.addAll(parents);
    return _ask(graph, byId, session.want(parents));
  }

  /// Return frontier events in [graph] with missing ancestors (null if there is
  /// no gap). For the account graph this includes every frontier event. For
  /// conversations it excludes events at the oldest stored rank.
  List<EventId>? _gap(GraphId graph) {
    final frontier = store.frontier(graph);
    if (frontier.isEmpty) {
      return null;
    }
    final oldest = graph == account
        ? null
        : store.eventsIn(graph).map((e) => e.$2.rank).reduce(min);
    final gap = [
      for (final (id, event) in frontier)
        if (oldest == null || event.rank > oldest) id,
    ];
    return gap.isEmpty ? null : gap;
  }
}
