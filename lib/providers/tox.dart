import 'dart:async';
import 'dart:math';

import 'package:btox/logger.dart';
import 'package:btox/models/bootstrap_nodes.dart';
import 'package:btox/models/crypto.dart';
import 'package:btox/models/profile_settings.dart';
import 'package:btox/providers/bootstrap_nodes.dart';
import 'package:btox/providers/profiles.dart';
import 'package:btox/providers/resolve_host.dart';
import 'package:btox/providers/tox_library.dart';
import 'package:flutter/foundation.dart' show kDebugMode, visibleForTesting;
import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:toxcore/ffi/toxcore.dart' as ffi show Toxcore;
import 'package:toxcore/tox.dart';
import 'package:toxcore/tox_events.dart';
import 'package:toxcore/tox_options.dart';

part 'tox.g.dart';

const _logger = Logger(['ToxProvider']);

final _ipv4 = RegExp(r'^\d{1,3}(\.\d{1,3}){3}$');

@riverpod
Future<Tox> tox(Ref ref, SecretKey secretKey, ToxAddressNospam nospam) async {
  final network = ref.watch(networkSettingsProvider(secretKey));
  if (network == null) {
    // Never start without the profile's proxy settings. This provider runs
    // again once they're known.
    return Completer<Tox>().future;
  }

  _logger.d('Creating Tox instance with nospam $nospam');
  // Disable UDP and local discovery because Toxcore only proxies TCP.
  final options = ToxOptions(
    ipv6Enabled: network.ipv6Enabled,
    udpEnabled: network.udpEnabled && !network.usesProxy,
    localDiscoveryEnabled: network.localDiscoveryEnabled && !network.usesProxy,
    proxyType: switch (network.proxyType) {
      ProxyType.none => OptionsProxyType.none,
      ProxyType.http => OptionsProxyType.http,
      ProxyType.socks5 => OptionsProxyType.socks5,
    },
    proxyHost: network.proxyHost,
    proxyPort: Port(network.proxyPort),
    savedata: secretKey.bytes,
    savedataType: OptionsSavedataType.secretKey,
  );

  final tox = ffi.Toxcore(await ref.read(toxFfiProvider.future), options);
  ref.onDispose(tox.kill);
  tox.selfSetNospam(nospam.value);
  _logger.d('Tox instance created: ${tox.selfGetAddress()}');
  return tox;
}

/// Generate a new Tox identity with a random nospam value.
@riverpod
Future<(SecretKey, PublicKey, ToxAddressNospam)> newIdentity(Ref ref) async {
  // Keep Tox offline because we only need a fresh key pair and nospam.
  const options = ToxOptions(udpEnabled: false, localDiscoveryEnabled: false);
  final tox = ffi.Toxcore(await ref.read(toxFfiProvider.future), options);
  try {
    return (
      tox.selfGetSecretKey(),
      tox.selfGetPublicKey(),
      ToxAddressNospam(tox.selfGetNospam()),
    );
  } finally {
    tox.kill();
  }
}

// Toxcore drops unreachable relays. After a network outage, it has none left
// and stays offline until we bootstrap new relays.
const _rebootstrapInterval = Duration(seconds: 30);

/// Bootstraps [tox] and gives [handle] its events in order, until Tox is
/// killed or [ref] is disposed. While Tox is offline, it bootstraps again
/// every [rebootstrapInterval].
void runTox(
  Ref ref,
  Tox tox,
  NetworkSettings network,
  void Function(Event) handle, {
  Duration rebootstrapInterval = _rebootstrapInterval,
}) {
  var disposed = false;
  ref.onDispose(() => disposed = true);

  final nodes = ref.read(bootstrapNodesProvider).nodes;
  final sinceBootstrap = Stopwatch();
  var bootstrapping = false;
  void bootstrap() {
    bootstrapping = true;
    sinceBootstrap
      ..reset()
      ..start();
    _logger.unawaited(
      'bootstrap Tox',
      _bootstrap(
        tox,
        nodes,
        network,
        () => !disposed && tox.isAlive,
      ).whenComplete(() => bootstrapping = false),
    );
  }

  bootstrap();

  Future<void> iterate() async {
    while (!disposed && tox.isAlive) {
      List<Event> events;
      try {
        events = tox.iterate();
      } on Object catch (e, stackTrace) {
        // If an event fails to decode, we drop the events from this iteration
        // and continue running.
        _logger.e('Failed to read Tox events: $e', stackTrace);
        events = const [];
      }
      for (final event in events) {
        if (event is ToxEventDhtNodesResponse) {
          continue;
        }
        // Release builds don't log message contents.
        final described = kDebugMode ? '$event' : '${event.runtimeType}';
        _logger.d('Tox event: $described');
        try {
          handle(event);
        } on Object catch (e, stackTrace) {
          _logger.e('Failed to handle $described: $e', stackTrace);
        }
      }
      if (tox.isAlive &&
          !bootstrapping &&
          tox.selfGetConnectionStatus() == Connection.none &&
          sinceBootstrap.elapsed >= rebootstrapInterval) {
        bootstrap();
      }
      await Future.delayed(Duration(milliseconds: tox.iterationInterval()));
    }
  }

  _logger.unawaited('run Tox', iterate());
}

// How many nodes Tox starts from.
const _bootstrapNodes = 8;

// Placeholder values the node list uses for a missing address.
const _noAddress = {'', '-', 'NONE'};

/// Select bootstrap nodes to try, putting nodes reached on the last TCP check
/// first. We shuffle both groups so a few offline nodes cannot fill all slots.
@visibleForTesting
List<BootstrapNode> bootstrapNodesToUse(
  List<BootstrapNode> nodes,
  NetworkSettings network, [
  Random? random,
]) {
  // Require IPv4 addresses when proxied because we resolve hostnames
  // directly.
  final usable =
      nodes
          .where(
            (node) =>
                node.tcpPorts.isNotEmpty &&
                !_noAddress.contains(node.ipv4) &&
                (!network.usesProxy || _ipv4.hasMatch(node.ipv4)),
          )
          .toList()
        ..shuffle(random);
  return [
    ...usable.where((node) => node.statusTcp),
    ...usable.where((node) => !node.statusTcp),
  ].take(_bootstrapNodes).toList(growable: false);
}

Future<void> _bootstrap(
  Tox tox,
  List<BootstrapNode> nodes,
  NetworkSettings network,
  bool Function() alive,
) async {
  final selected = bootstrapNodesToUse(nodes, network);
  _logger.d('Got ${nodes.length} bootstrap nodes; using ${selected.length}');
  await Future.wait(
    selected.map((node) async {
      final address = _ipv4.hasMatch(node.ipv4)
          ? node.ipv4
          : await resolveHost(node.ipv4);
      if (address == null) {
        _logger.w('Failed to look up ${node.ipv4}');
        return;
      }
      if (!alive()) {
        return;
      }
      try {
        // Add the relay first, because bootstrapping fails without a network.
        tox.addTcpRelay(address, Port(node.tcpPorts.first), node.publicKey);
        tox.bootstrap(address, Port(node.port), node.publicKey);
      } on ApiException catch (e) {
        _logger.w('Failed to bootstrap from ${node.ipv4}: $e');
      }
    }),
  );
}
