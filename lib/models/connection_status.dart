import 'package:btox/models/id.dart';
import 'package:btox/models/persistence.dart';
import 'package:freezed_annotation/freezed_annotation.dart';
import 'package:toxcore/tox.dart';

part 'connection_status.freezed.dart';

enum ProxyProblem { rejected, unreachable }

typedef ConnectionStatuses = Map<Id<Profiles>, ConnectionStatus>;

@freezed
abstract class ConnectionStatus with _$ConnectionStatus {
  const factory ConnectionStatus({
    required Connection connection,
    ProxyProblem? proxyProblem,
    @Default('') String proxy,

    /// Whether a linked account has caught up with the home in this session.
    @Default(false) bool caughtUp,
  }) = _ConnectionStatus;

  const ConnectionStatus._();

  factory ConnectionStatus.fromMessage(List<Object?> message) {
    final [
      connection as String,
      problem as String?,
      proxy as String,
      caughtUp as bool,
    ] = message;
    return ConnectionStatus(
      connection: Connection.values.byName(connection),
      proxyProblem: problem == null
          ? null
          : ProxyProblem.values.byName(problem),
      proxy: proxy,
      caughtUp: caughtUp,
    );
  }

  bool get online => connection != Connection.none;

  List<Object?> toMessage() => [
    connection.name,
    proxyProblem?.name,
    proxy,
    caughtUp,
  ];
}

String connectionStatusText(ConnectionStatus? status) => switch (status) {
  null => 'Offline',
  ConnectionStatus(proxyProblem: ProxyProblem.rejected, :final proxy) =>
    "Can't use proxy $proxy",
  ConnectionStatus(proxyProblem: ProxyProblem.unreachable, :final proxy) =>
    "Can't reach proxy at $proxy",
  ConnectionStatus(online: false) => 'Connecting…',
  ConnectionStatus(connection: Connection.tcp) => 'Online via TCP relay',
  ConnectionStatus() => 'Online',
};

/// Single-line connection summary across all accounts (for the background
/// service notification).
String connectionSummaryText(Iterable<ConnectionStatus>? statuses) {
  final all = statuses?.toList() ?? const [];
  if (all.length <= 1) {
    return connectionStatusText(all.firstOrNull);
  }
  if (all.where((s) => s.proxyProblem != null).firstOrNull case final s?) {
    return connectionStatusText(s);
  }
  final online = all.where((s) => s.online).length;
  return online == all.length
      ? '$online accounts online'
      : '$online of ${all.length} accounts online';
}

/// Return a status line per account when multiple accounts exist.
List<String> connectionStatusLines(
  ConnectionStatuses statuses,
  Map<Id<Profiles>, String> names,
) => statuses.length < 2
    ? const []
    : [
        for (final MapEntry(:key, :value) in statuses.entries)
          '${names[key] ?? key.value}: ${connectionStatusText(value)}',
      ];
