import 'dart:ffi';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'dart:ui' show Locale;

import 'package:btox/db/database.dart';
import 'package:btox/l10n/generated/app_localizations.dart';
import 'package:btox/models/bootstrap_nodes.dart';
import 'package:btox/models/connection_status.dart';
import 'package:btox/models/crypto.dart';
import 'package:btox/models/profile_settings.dart';
import 'package:btox/providers/bootstrap_nodes.dart';
import 'package:btox/providers/database.dart';
import 'package:btox/providers/profiles.dart';
import 'package:btox/providers/tox.dart';
import 'package:btox/providers/tox_library.dart';
import 'package:btox/services/tox_session.dart';
import 'package:btox/sync/fact.dart' hide Connection;
import 'package:btox/sync/fact.dart' as fact show Connection;
import 'package:btox/sync/frames.dart';
import 'package:btox/sync/session_message.dart';
import 'package:drift/native.dart';
import 'package:ffi/ffi.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:riverpod/misc.dart' show Override;
import 'package:riverpod/riverpod.dart';
import 'package:toxcore/ffi/generated/toxcore.ffi.dart' as gen;
import 'package:toxcore/ffi/tox_library.ffi.dart' as tox_lib;
import 'package:toxcore/tox.dart';
import 'package:toxcore/tox_events.dart';

import '../mocks/fake_bootstrap_nodes.dart';
import '../mocks/fake_toxcore.dart';

void main() {
  final l10n = lookupAppLocalizations(const Locale('en'));

  test('tox restarts with the profile network settings', () async {
    final db = Database(NativeDatabase.memory());
    final secretKey = SecretKey(Uint8List.fromList(List.filled(32, 1)));
    final nospam = ToxAddressNospam(0);
    final id = await db.addProfile(
      ProfilesCompanion.insert(
        settings: const ProfileSettings(nickname: 'Me', statusMessage: ''),
        secretKey: secretKey,
        publicKey: PublicKey(Uint8List(32)),
        nospam: nospam,
      ),
    );
    final lib = tox_lib.ToxLibrary(
      malloc,
      gen.ToxFfi(DynamicLibrary.open('linux/vendored/libtoxcore.so')),
    );
    final container = ProviderContainer(
      overrides: [
        databaseProvider.overrideWith((ref) => db),
        toxFfiProvider.overrideWith((ref) => lib),
      ],
    );
    addTearDown(() async {
      container.dispose();
      await db.close();
    });
    final provider = toxProvider(secretKey, nospam);
    container.listen(provider, (_, _) {});

    Future<AsyncValue<Tox>> restart(NetworkSettings network) async {
      final previous = container.read(provider).value;
      await db.updateProfileSettings(id, (s) => s.copyWith(network: network));
      for (var i = 0; i < 100; i++) {
        await Future.delayed(const Duration(milliseconds: 10));
        final state = container.read(provider);
        if (state.hasError ||
            (!state.isLoading && !identical(state.value, previous))) {
          return state;
        }
      }
      fail('Tox did not restart');
    }

    await container.read(provider.future);
    final first = await restart(
      const NetworkSettings(udpEnabled: false, localDiscoveryEnabled: false),
    );
    expect(first.requireValue.isAlive, isTrue);

    final second = await restart(
      const NetworkSettings(proxyType: ProxyType.socks5, proxyPort: 0),
    );
    expect(first.requireValue.isAlive, isFalse);
    expect(second.error, isA<ApiException>());
  });

  group('runTox', () {
    List<Event> run(
      FakeToxcore tox,
      void Function(Event) handle, {
      Duration rebootstrapInterval = const Duration(minutes: 1),
      List<BootstrapNode>? nodes,
    }) {
      final container = ProviderContainer(
        overrides: [
          bootstrapNodesProvider.overrideWith(
            nodes == null
                ? fakeBootstrapNodesProvider
                : (ref) => BootstrapNodeList(nodes: nodes),
          ),
        ],
      );
      addTearDown(() {
        container.dispose();
        tox.kill();
      });
      final events = <Event>[];
      container.listen(
        Provider(
          (ref) => runTox(ref, tox, const NetworkSettings(), (event) {
            events.add(event);
            handle(event);
          }, rebootstrapInterval: rebootstrapInterval),
        ),
        (_, _) {},
      );
      return events;
    }

    const connected = ToxEventSelfConnectionStatus(
      connectionStatus: Connection.udp,
    );

    test('gives the events in order, without DHT node responses', () async {
      final tox = FakeToxcore();
      final events = run(tox, (_) {});
      final message = ToxEventFriendMessage(
        friendNumber: const FriendNumber(0),
        friendPublicKey: Uint8List(32),
        type: MessageType.normal,
        message: Uint8List(1),
      );
      tox
        ..pushEvent(
          ToxEventDhtNodesResponse(
            publicKey: PublicKey(Uint8List(32)),
            ip: '127.0.0.1',
            port: Port(33445),
          ),
        )
        ..pushEvent(connected)
        ..pushEvent(message);

      await Future.delayed(const Duration(milliseconds: 50));
      expect(events, [connected, message]);
    });

    test('goes on after events it can\'t read', () async {
      final tox = FakeToxcore();
      final events = run(tox, (_) {});
      tox.iterateError = ArgumentError('Unknown value');
      await Future.delayed(const Duration(milliseconds: 50));
      tox.pushEvent(connected);

      await Future.delayed(const Duration(milliseconds: 50));
      expect(events, [connected]);
    });

    test('gets relays again while offline', () async {
      final tox = FakeToxcore();
      run(tox, (_) {}, rebootstrapInterval: const Duration(milliseconds: 50));
      await Future.delayed(const Duration(milliseconds: 10));
      expect(tox.tcpRelaysAdded, 1);

      await Future.delayed(const Duration(milliseconds: 200));
      expect(tox.tcpRelaysAdded, greaterThan(2));

      tox.pushEvent(connected);
      await Future.delayed(const Duration(milliseconds: 50));
      final online = tox.tcpRelaysAdded;
      await Future.delayed(const Duration(milliseconds: 200));
      expect(tox.tcpRelaysAdded, online);
    });

    test('gives toxcore addresses, not host names', () async {
      final tox = FakeToxcore();
      run(
        tox,
        (_) {},
        nodes: [
          BootstrapNode(
            ipv4: 'localhost',
            port: 33445,
            publicKey: PublicKey(Uint8List(32)),
            tcpPorts: [33446],
          ),
        ],
      );
      await Future.delayed(const Duration(milliseconds: 50));
      expect(tox.bootstrapHosts, ['127.0.0.1', '127.0.0.1']);
    });

    test('starts from nodes the list reached, not always the same', () {
      BootstrapNode node(String ip, {bool up = true}) => BootstrapNode(
        ipv4: ip,
        port: 33445,
        tcpPorts: const [443],
        publicKey: PublicKey(Uint8List(32)),
        statusTcp: up,
      );
      final nodes = [
        for (var i = 0; i < 10; i++) node('10.0.0.$i', up: i >= 5),
        node('node.example'),
      ];
      List<String> used(NetworkSettings network, int seed) => [
        for (final n in bootstrapNodesToUse(nodes, network, Random(seed)))
          n.ipv4,
      ];

      final direct = used(const NetworkSettings(), 1);
      expect(direct, hasLength(8));
      expect(
        direct.take(6),
        everyElement(isNot(matches(r'^10\.0\.0\.[0-4]$'))),
      );
      expect(used(const NetworkSettings(), 2), isNot(direct));
      // A proxy does not accept hostnames.
      expect(
        used(
          const NetworkSettings(
            proxyType: ProxyType.socks5,
            proxyHost: 'localhost',
            proxyPort: 9050,
          ),
          1,
        ),
        isNot(contains('node.example')),
      );
      // Nodes without an IPv4 address.
      expect(
        bootstrapNodesToUse([
          node('NONE'),
          node(''),
          node('-'),
        ], const NetworkSettings()),
        isEmpty,
      );
    });

    test('keeps going when bootstrapping or an event fails', () async {
      final tox = FakeToxcore()..throwOnBootstrap = true;
      final events = run(tox, (_) => throw StateError('failed'));
      tox
        ..pushEvent(connected)
        ..pushEvent(connected);

      await Future.delayed(const Duration(milliseconds: 50));
      expect(events, [connected, connected]);
      expect(tox.tcpRelaysAdded, 1);
    });
  });

  group('the status of an account', () {
    final secretKey = SecretKey(Uint8List(32));
    final nospam = ToxAddressNospam(0);

    Future<List<ConnectionStatus>> watch(
      List<Override> overrides,
      bool Function(List<ConnectionStatus>) until, {
      ToxAddress? home,
    }) async {
      final db = Database(NativeDatabase.memory());
      final profileId = await db.addProfile(
        ProfilesCompanion.insert(
          settings: const ProfileSettings(nickname: 'Me', statusMessage: ''),
          secretKey: secretKey,
          publicKey: PublicKey(Uint8List(32)),
          nospam: nospam,
          home: Value(home),
        ),
      );
      final container = ProviderContainer(
        overrides: [
          databaseProvider.overrideWith((ref) => db),
          bootstrapNodesProvider.overrideWith(fakeBootstrapNodesProvider),
          proxyCheckDelayProvider.overrideWithValue(Duration.zero),
          ...overrides,
        ],
      );
      addTearDown(() async {
        container.dispose();
        await db.close();
      });
      final statuses = <ConnectionStatus>[];
      container.listen(
        selfConnectionStatusProvider(profileId, secretKey, nospam),
        (_, status) => statuses.add(status),
        fireImmediately: true,
      );
      for (var i = 0; i < 200 && !until(statuses); i++) {
        await Future.delayed(const Duration(milliseconds: 10));
      }
      return statuses;
    }

    test('an unreachable proxy shows until Tox connects', () async {
      final closed = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final port = closed.port;
      await closed.close();
      final fakeTox = FakeToxcore();
      addTearDown(fakeTox.kill);

      final statuses = await watch([
        toxProvider(secretKey, nospam).overrideWith((ref) => fakeTox),
        networkSettingsProvider(secretKey).overrideWithValue(
          NetworkSettings(proxyType: ProxyType.socks5, proxyPort: port),
        ),
      ], (statuses) => statuses.last.proxyProblem != null);
      expect(statuses.last.proxyProblem, ProxyProblem.unreachable);
      expect(
        connectionStatusText(l10n, statuses.last),
        "Can't reach proxy 127.0.0.1:$port",
      );

      fakeTox.pushEvent(
        ToxEventSelfConnectionStatus(connectionStatus: Connection.tcp),
      );
      for (var i = 0; i < 100 && !statuses.last.online; i++) {
        await Future.delayed(const Duration(milliseconds: 10));
      }
      expect(statuses.last.proxyProblem, isNull);
      expect(statuses.last.online, isTrue);
    });

    test('a linked account is as online as its home says it is', () async {
      final home = PublicKey(Uint8List(32)..fillRange(0, 32, 1));
      final fakeTox = FakeToxcore();
      addTearDown(fakeTox.kill);
      final statuses = await watch(
        [
          toxProvider(secretKey, nospam).overrideWith((ref) => fakeTox),
          networkSettingsProvider(
            secretKey,
          ).overrideWithValue(const NetworkSettings()),
        ],
        (_) => fakeTox.friends.contains(home),
        home: ToxAddress.of(home, nospam),
      );
      Future<String> shownAfter(List<Event> events) async {
        events.forEach(fakeTox.pushEvent);
        await Future.delayed(const Duration(milliseconds: 100));
        return connectionStatusText(l10n, statuses.last);
      }

      ToxEventFriendConnectionStatus reaches(Connection connection) =>
          ToxEventFriendConnectionStatus(
            friendNumber: FriendNumber(0),
            friendPublicKey: home.bytes,
            connectionStatus: connection,
          );
      List<Event> says(SessionMessage message) => [
        for (final frame in frames(message.encode()))
          ToxEventFriendLosslessPacket(
            friendNumber: FriendNumber(0),
            friendPublicKey: home.bytes,
            data: frame,
          ),
      ];

      expect(
        await shownAfter([
          const ToxEventSelfConnectionStatus(connectionStatus: Connection.udp),
        ]),
        'Connecting…',
      );
      expect(
        await shownAfter([
          reaches(Connection.udp),
          ...says(const Hello(features: Features.accountSync)),
          ...says(
            const FactsUpdate([
              (Subject.account(), FactValue.connection(fact.Connection.tcp)),
            ], all: true),
          ),
        ]),
        'Online (TCP)',
      );
      expect(await shownAfter([reaches(Connection.none)]), 'Connecting…');
    });

    test('a proxy toxcore rejects shows as rejected', () async {
      final statuses = await watch([
        toxProvider(secretKey, nospam).overrideWith(
          (ref) => throw const ApiException(NewError.proxyBadHost),
        ),
        networkSettingsProvider(secretKey).overrideWithValue(
          const NetworkSettings(
            proxyType: ProxyType.socks5,
            proxyHost: 'no.such.host',
          ),
        ),
      ], (statuses) => statuses.last.proxyProblem == ProxyProblem.rejected);
      expect(statuses.last.proxyProblem, ProxyProblem.rejected);
      expect(
        connectionStatusText(l10n, statuses.last),
        "Can't use proxy no.such.host:9050",
      );
    });
  });
}
