import 'package:btox/l10n/generated/app_localizations.dart';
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

String connectionStatusText(AppLocalizations l10n, ConnectionStatus? status) =>
    switch (status) {
      null => l10n.offline,
      ConnectionStatus(proxyProblem: ProxyProblem.rejected, :final proxy) =>
        l10n.proxyRejected(proxy),
      ConnectionStatus(proxyProblem: ProxyProblem.unreachable, :final proxy) =>
        l10n.proxyUnreachable(proxy),
      ConnectionStatus(online: false) => l10n.connecting,
      ConnectionStatus(connection: Connection.tcp) => '${l10n.online} (TCP)',
      ConnectionStatus() => l10n.online,
    };

/// Single-line connection summary across all accounts (for the background
/// service notification).
String connectionSummaryText(
  AppLocalizations l10n,
  Iterable<ConnectionStatus>? statuses,
) {
  final all = statuses?.toList() ?? const [];
  if (all.length <= 1) {
    return connectionStatusText(l10n, all.firstOrNull);
  }
  if (all.where((s) => s.proxyProblem != null).firstOrNull case final s?) {
    return connectionStatusText(l10n, s);
  }
  final online = all.where((s) => s.online).length;
  return online == all.length ? l10n.online : l10n.onlineOf(online, all.length);
}

/// Return a status line per account when multiple accounts exist.
List<String> connectionStatusLines(
  AppLocalizations l10n,
  ConnectionStatuses statuses,
  Map<Id<Profiles>, String> names,
) => statuses.length < 2
    ? const []
    : [
        for (final MapEntry(:key, :value) in statuses.entries)
          '${names[key] ?? key.value}: ${connectionStatusText(l10n, value)}',
      ];
