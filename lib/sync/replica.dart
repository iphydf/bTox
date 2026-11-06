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

/// How many of a conversation's latest events a replica first asks for.
const historyPage = 50;

/// The most History answers hold, as the home device caps them.
const maxHistory = 500;

/// A copy of an account kept from its home device. It only decides, and the
/// caller stores and sends.
final class Replica {
  final PublicKey device;
  final PublicKey home;
  final GraphId account;
  final store = EventStore();
  var _session = false;
  // Conversations whose latest page has been asked for in this session.
  final _paged = <GraphId>{};
  // The home device is still answering about these graphs. Each has the
  // event that ends its answers.
  final _asking = <GraphId, EventId>{};
  // Events whose ancestors were asked for in this session.
  final _below = <EventId>{};
  // Parents asked for by ID in this session.
  final _wanted = <EventId>{};
  final _fold = AccountFold();
  AccountState? _state;
  // Each friend by the graph of their conversation.
  Map<GraphId, PublicKey>? _friends;

  Replica({required this.device, required this.home})
    : account = GraphId.account(home);

  static const hello = Hello(features: Features.accountSync);

  bool get inSession => _session;

  AccountState get state => _state ??= _fold.update(store.eventsIn(account));

  Map<GraphId, PublicKey> get _friendIn => _friends ??= {
    for (final pk in state.friends.keys) GraphId.friend(home, pk): pk,
  };

  void _accountChanged() {
    _state = null;
    _friends = null;
  }

  /// Adds an event this device saved before.
  void load(Uint8List bytes) {
    final (_, event) = store.insert(bytes);
    if (event.graph == account) {
      _accountChanged();
    }
  }

  /// When the home device paired this one, by the home's clock.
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

  /// Whether the home device takes what this device writes in [graph]'s
  /// conversation: one with a friend or in a chat joined.
  bool canWrite(GraphId graph) =>
      (state.friends[_friendIn[graph]]?.wanted ?? false) ||
      (_chatOf(graph)?.joined ?? false);

  String? selfNameIn(GraphId graph) => _chatOf(graph)?.selfName ?? state.name;

  /// The chat whose conversation [graph] is.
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
  }

  /// The replies to a message from the home device, and the events it added
  /// to [store].
  ({List<SessionMessage> replies, List<NewEvent> added}) received(
    SessionMessage message,
  ) {
    if (message case Hello(:final features)) {
      _session = features.contains(Features.accountSync);
      _forget();
      if (!_session) {
        return (replies: const [], added: const []);
      }
      // Ask again about the gaps from before, for example after we stopped
      // in the middle of catching up. We may hold the home's heads already,
      // and then nothing else in the session would make us ask.
      final graphs = store.graphs.toList()
        ..sort((a, b) => compareBytes(a.bytes, b.bytes));
      return (
        replies: [
          session.summary(store),
          for (final graph in graphs) ..._next(graph, false),
        ],
        added: const [],
      );
    }
    if (!_session) {
      return (replies: const [], added: const []);
    }
    if (message case Events(:final events)) {
      return _add(events);
    }
    return (replies: session.answer(store, message), added: const []);
  }

  /// An event by this device, after the heads it knows. It's added with
  /// [written], once it's stored.
  NewEvent author(GraphId graph, DateTime time, EventContent content) =>
      store.author(graph, device, time, content);

  /// What to send the home device for an event this device wrote: nothing
  /// outside a session, where the next one's summaries catch up.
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

  /// Asks the home device about [events] of a graph with [messages]. The
  /// home device answers in the order asked. So the newest of the events,
  /// which is held here, is asked for last: when it comes, the answers
  /// before it are complete. Until then nothing else is asked about the
  /// graph, because an answer may still bring it.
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
      try {
        final (id, event) = store.insert(bytes);
        added.add((id, event, bytes));
        came.add(event.graph);
      } on FormatException catch (e) {
        _logger.w('Dropped an unreadable event: $e');
      }
    }
    final ended = {for (final bytes in events) EventId.of(bytes)};
    _asking.removeWhere((_, end) => ended.contains(end));
    final replies = <SessionMessage>[];
    for (final graph in came) {
      final grew = added.any((e) => e.$2.graph == graph);
      if (grew && graph == account) {
        _accountChanged();
      }
      replies.addAll(_next(graph, grew));
    }
    return (replies: replies, added: added);
  }

  /// What to ask next about a graph that events came for.
  ///
  /// An event with none of its parents starts a History, once. The home
  /// device walks back from the parents, and none of them is here. From an
  /// event with some of its parents it would walk through the ones held here
  /// again. So the missing parents of those are asked for by ID first, once,
  /// and the parents that a History didn't bring.
  List<SessionMessage> _next(GraphId graph, bool grew) {
    if (_asking.containsKey(graph)) {
      return const [];
    }
    final gap = _gap(graph);
    if (gap == null) {
      return grew && graph != account && _paged.add(graph)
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
      return _history(graph, gap.where(fresh).toList(), maxHistory);
    }
    _wanted.addAll(parents);
    return _ask(graph, byId, session.want(parents));
  }

  /// The events to ask for the ancestors of, while [graph] has a gap: all
  /// the account's, and of a conversation the part between its latest
  /// events and the older ones held here.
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
