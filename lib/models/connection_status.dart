import 'package:btox/l10n/generated/app_localizations.dart';
import 'package:btox/models/id.dart';
import 'package:btox/models/persistence.dart';
import 'package:freezed_annotation/freezed_annotation.dart';
import 'package:toxcore/tox.dart';

part 'connection_status.freezed.dart';

enum ProxyProblem { rejected, unreachable }

typedef ConnectionStatuses = Map<Id<Profiles>, ConnectionStatus>;

/// The session of a linked account with its home. It contains the connection of
/// the home (none without a session), and whether we caught up with the home.
typedef HomeSession = ({Connection connection, bool caughtUp});

@freezed
abstract class ConnectionStatus with _$ConnectionStatus {
  const factory ConnectionStatus({
    /// The connection of this device.
    required Connection connection,
    ProxyProblem? proxyProblem,
    @Default('') String proxy,

    /// Null if the account isn't linked.
    HomeSession? home,
  }) = _ConnectionStatus;

  const ConnectionStatus._();

  factory ConnectionStatus.fromMessage(List<Object?> message) {
    final [
      connection as String,
      problem as String?,
      proxy as String,
      homeConnection as String?,
      caughtUp as bool?,
    ] = message;
    return ConnectionStatus(
      connection: Connection.values.byName(connection),
      proxyProblem: problem == null
          ? null
          : ProxyProblem.values.byName(problem),
      proxy: proxy,
      home: homeConnection == null || caughtUp == null
          ? null
          : (
              connection: Connection.values.byName(homeConnection),
              caughtUp: caughtUp,
            ),
    );
  }

  /// The connection of the account. For a linked account, this is the
  /// connection of its home.
  Connection get accountConnection => home?.connection ?? connection;

  bool get online => accountConnection != Connection.none;

  List<Object?> toMessage() => [
    connection.name,
    proxyProblem?.name,
    proxy,
    home?.connection.name,
    home?.caughtUp,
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
      ConnectionStatus(accountConnection: Connection.tcp) =>
        '${l10n.online} (TCP)',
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
