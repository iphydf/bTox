import 'package:btox/db/database.dart';
import 'package:btox/models/persistence.dart';
import 'package:btox/providers/database.dart';
import 'package:btox/providers/profiles.dart';
import 'package:btox/services/stay_online_policy.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:riverpod/riverpod.dart';

const _grace = Duration(milliseconds: 50);

Future<void> _pastGrace() => Future.delayed(_grace * 3);

void main() {
  late int stops;
  late List<bool> bootModes;
  late StayOnlinePolicy policy;

  setUp(() {
    stops = 0;
    bootModes = [];
    policy = StayOnlinePolicy(
      onStop: () => stops++,
      onAutoStartOnBoot: bootModes.add,
      grace: _grace,
      wakeLimit: _grace * 4,
    );
    addTearDown(policy.dispose);
  });

  test('stops once no UI has been open for the grace period', () async {
    policy
      ..uiCount = 1
      ..uiCount = 0
      ..uiCount = 1;
    await _pastGrace();
    expect(stops, 0);

    policy.uiCount = 0;
    await _pastGrace();
    expect(stops, 1);
  });

  test('stays online while the setting says so', () async {
    policy.whileClosed = WhileClosed.stayOnline;
    await _pastGrace();
    expect(stops, 0);

    policy.whileClosed = WhileClosed.offline;
    await _pastGrace();
    expect(stops, 1);
  });

  test('waits to be woken only if every account has a home', () async {
    policy.whileClosed = WhileClosed.wake;
    await _pastGrace();
    expect(stops, 0);
    expect(bootModes, [true]);

    policy.allLinked = true;
    await _pastGrace();
    expect(stops, 1);
    expect(bootModes, [true, false]);
  });

  test('stays online after waking until the accounts have caught up', () async {
    policy
      ..whileClosed = WhileClosed.wake
      ..allLinked = true
      ..wake();
    await _pastGrace();
    expect(stops, 0);

    policy.caughtUp = true;
    await _pastGrace();
    expect(stops, 1);
  });

  test('stays awake no longer than the limit', () async {
    policy
      ..whileClosed = WhileClosed.wake
      ..allLinked = true
      ..wake();
    await _pastGrace();
    expect(stops, 0);

    await _pastGrace();
    expect(stops, 1);
  });

  test('a wake while caught up keeps nothing online', () async {
    policy
      ..whileClosed = WhileClosed.wake
      ..allLinked = true
      ..caughtUp = true
      ..wake();
    await _pastGrace();
    expect(stops, 1);
  });

  test('stays online through a call', () async {
    policy.inCall = true;
    await _pastGrace();
    expect(stops, 0);

    policy.inCall = false;
    await _pastGrace();
    expect(stops, 1);
  });

  test('sets the boot mode once known, and again when a UI opens', () {
    policy
      ..uiCount = 1
      ..whileClosed = null;
    expect(bootModes, isEmpty);

    policy
      ..whileClosed = WhileClosed.stayOnline
      ..uiCount = 2;
    expect(bootModes, [true, true]);
  });

  group('whileClosedProvider', () {
    late Database db;
    late ProviderContainer container;

    setUp(() {
      db = Database(NativeDatabase.memory());
      addTearDown(db.close);
      container = ProviderContainer(
        overrides: [databaseProvider.overrideWith((ref) => db)],
      );
      addTearDown(container.dispose);
    });

    Future<WhileClosed?> settled() async {
      container.listen(whileClosedProvider, (_, _) {});
      await container.read(appSettingsProvider.future);
      return container.read(whileClosedProvider);
    }

    test('is unknown while loading, then online by default', () async {
      expect(container.read(whileClosedProvider), isNull);
      expect(await settled(), WhileClosed.stayOnline);
    });

    test('follows the app setting', () async {
      await db.updateAppSettings(
        const AppSettingsCompanion(whileClosed: Value(WhileClosed.offline)),
      );
      expect(await settled(), WhileClosed.offline);
    });
  });
}
