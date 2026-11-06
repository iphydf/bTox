import 'dart:ui' show Locale;

import 'package:btox/l10n/generated/app_localizations.dart';
import 'package:btox/models/connection_status.dart';
import 'package:btox/models/id.dart';
import 'package:btox/models/persistence.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:toxcore/tox.dart';

void main() {
  const online = ConnectionStatus(connection: Connection.udp);
  const connecting = ConnectionStatus(connection: Connection.none);
  final l10n = lookupAppLocalizations(const Locale('en'));

  test('the summary counts the accounts online unless all are', () {
    expect(connectionSummaryText(l10n, [online]), 'Online');
    expect(connectionSummaryText(l10n, [online, online]), 'Online');
    expect(connectionSummaryText(l10n, [online, connecting]), 'Online: 1 of 2');
  });

  test('the lines name each account', () {
    final alice = Id<Profiles>(1);
    final bob = Id<Profiles>(2);
    final names = {alice: 'Alice', bob: 'Bob'};
    expect(connectionStatusLines(l10n, {alice: online}, names), isEmpty);
    expect(
      connectionStatusLines(l10n, {alice: online, bob: connecting}, names),
      ['Alice: Online', 'Bob: Connecting…'],
    );
  });
}
