import 'dart:async';
import 'dart:math';

import 'package:btox/logger.dart';
import 'package:btox/models/bootstrap_nodes.dart';
import 'package:btox/models/crypto.dart';
import 'package:btox/models/profile_settings.dart';
import 'package:btox/providers/bootstrap_nodes.dart';
import 'package:btox/providers/profiles.dart';
import 'package:btox/providers/tox_library.dart';
import 'package:flutter/foundation.dart' show kDebugMode, visibleForTesting;
import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:toxcore/ffi/toxcore.dart' as ffi show Toxcore;
import 'package:toxcore/tox.dart' as toxcore show ProxyType;
import 'package:toxcore/tox.dart' hide ProxyType;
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
  // Toxcore only sends TCP through the proxy.
  final options = ToxOptions(
    ipv6Enabled: network.ipv6Enabled,
    udpEnabled: network.udpEnabled && !network.usesProxy,
    localDiscoveryEnabled: network.localDiscoveryEnabled && !network.usesProxy,
    proxyType: switch (network.proxyType) {
      ProxyType.none => toxcore.ProxyType.none,
      ProxyType.http => toxcore.ProxyType.http,
      ProxyType.socks5 => toxcore.ProxyType.socks5,
    },
    proxyHost: network.proxyHost,
    proxyPort: Port(network.proxyPort),
    savedata: secretKey.bytes,
    savedataType: SavedataType.secretKey,
  );

  final tox = ffi.Toxcore(await ref.read(toxFfiProvider.future), options);
  ref.onDispose(tox.kill);
  tox.selfSetNospam(nospam.value);
  _logger.d('Tox instance created: ${tox.selfGetAddress()}');
  return tox;
}

/// Tox picks a random nospam, so a public key alone can't send a friend
/// request.
@riverpod
Future<(SecretKey, PublicKey, ToxAddressNospam)> newIdentity(Ref ref) async {
  // Offline, since only the identity is needed.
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

// Toxcore drops relays it can't reach, so after a network drop it has none
// left and stays offline until it gets new ones.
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
  void bootstrap() {
    _bootstrap(tox, nodes, network);
    sinceBootstrap
      ..reset()
      ..start();
  }

  bootstrap();

  Future<void> iterate() async {
    while (!disposed && tox.isAlive) {
      List<Event> events;
      try {
        events = tox.iterate();
      } on Object catch (e, stackTrace) {
        // Such as a friend's event this can't read: the round's events are
        // lost, but Tox goes on.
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

// What the node list says for an address a node doesn't have.
const _noAddress = {'', '-', 'NONE'};

/// The nodes to start from: those the list last reached first, and in a
/// different order each time, so a few that are down can't take every place.
@visibleForTesting
List<BootstrapNode> bootstrapNodesToUse(
  List<BootstrapNode> nodes,
  NetworkSettings network, [
  Random? random,
]) {
  // Toxcore would resolve hostnames itself, outside the proxy.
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

void _bootstrap(Tox tox, List<BootstrapNode> nodes, NetworkSettings network) {
  final selected = bootstrapNodesToUse(nodes, network);
  _logger.d('Got ${nodes.length} bootstrap nodes; using ${selected.length}');
  for (final node in selected) {
    try {
      tox.bootstrap(node.ipv4, Port(node.port), node.publicKey);
      tox.addTcpRelay(node.ipv4, Port(node.tcpPorts.first), node.publicKey);
    } on ApiException catch (e) {
      _logger.w('Failed to bootstrap from ${node.ipv4}: $e');
    }
  }
}
