import 'dart:async';

import 'package:flutter_test/flutter_test.dart';

/// Run database and background work in real time (outside the fake async test
/// zone) and pump frames until [until] returns true. If [until] is null, wait a
/// few cycles for pending work to finish.
Future<void> settle(
  WidgetTester tester, {
  FutureOr<bool> Function()? until,
  Duration timeout = const Duration(seconds: 10),
}) async {
  final deadline = DateTime.now().add(timeout);
  for (var i = 0; ; i++) {
    await tester.runAsync(
      () => Future.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump(const Duration(milliseconds: 20));
    if (until == null
        ? i >= 4
        : (await tester.runAsync(() async => until()))!) {
      return;
    }
    if (DateTime.now().isAfter(deadline)) {
      fail('Gave up waiting after $timeout');
    }
  }
}
