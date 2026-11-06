import 'dart:convert';

import 'package:btox/background_service.dart';
import 'package:btox/db/database.dart';
import 'package:btox/db/shared.dart';
import 'package:btox/logger.dart';
import 'package:btox/platform/any_platform.dart';
import 'package:drift/drift.dart';
import 'package:flutter/services.dart';
import 'package:unifiedpush_platform_interface/data/push_endpoint.dart';
import 'package:unifiedpush_platform_interface/data/push_message.dart';
import 'package:unifiedpush_platform_interface/unifiedpush_platform_interface.dart';

const _logger = Logger(['Push']);

const _apps = MethodChannel('btox/apps');

/// The instance name of our registration with the push app. All accounts share
/// it.
const _instance = 'default';

UnifiedPushPlatform get _push => UnifiedPushPlatform.instance;

/// Listens for the push app. Call this whenever bTox starts: with its UI, or
/// in the background for a push.
Future<void> initializePush() async {
  if (!AnyPlatform.instance.isAndroid) {
    return;
  }
  await _push.initializeCallback(
    onNewEndpoint: (endpoint, _) =>
        _logger.unawaited('save the push endpoint', _saveEndpoint(endpoint)),
    onUnregistered: (_) =>
        _logger.unawaited('forget the push endpoint', _saveEndpoint(null)),
    onRegistrationFailed: (reason, _) =>
        _logger.w('The push app turned us down: $reason'),
    onMessage: (message, _) => _logger.unawaited('take a push', _take(message)),
  );
  // The push app wants to hear from us at every start.
  if (await _push.getDistributor() != null) {
    await _register();
  }
}

Future<void> _register() => _push.register(_instance, const [], null, null);

/// The push apps installed, by package name.
Future<List<String>> pushApps() async => AnyPlatform.instance.isAndroid
    ? await _push.getDistributors(const [])
    : const [];

/// The name of the push app [app] (a package name), or null if it's gone.
Future<String?> pushAppName(String app) =>
    _apps.invokeMethod<String>('label', app);

/// Asks [app] (a package name) to wake bTox. The endpoint comes later.
Future<void> wakeThrough(String app) async {
  await _push.saveDistributor(app);
  await _register();
}

/// Tells the push app that bTox no longer wants to be woken.
Future<void> stopWaking() async {
  if (AnyPlatform.instance.isAndroid) {
    await _push.unregister(_instance);
  }
}

/// The database, served by the background service, which this starts if
/// needed.
Future<Database> _database() async {
  await ensureServiceRunning();
  return connectToHostedDatabase();
}

Future<void> _saveEndpoint(PushEndpoint? endpoint) async {
  final keys = endpoint?.pubKeySet;
  Uint8List? decoded(String? key) =>
      key == null ? null : base64Url.decode(base64.normalize(key));
  final db = await _database();
  try {
    await db.updateAppSettings(
      AppSettingsCompanion(
        pushUrl: Value(keys == null ? null : endpoint!.url),
        pushKey: Value(decoded(keys?.pubKey)),
        pushAuth: Value(decoded(keys?.auth)),
      ),
    );
  } finally {
    await db.close();
  }
}

/// Hand a push to the background service, which wakes up. A push carries
/// nothing. Only our home can encrypt it, so we drop pushes we can't decrypt.
Future<void> _take(PushMessage message) async {
  if (!message.decrypted) {
    _logger.w('Dropped a push that we could not decrypt');
    return;
  }
  final db = await _database();
  try {
    await db.addPush();
  } finally {
    await db.close();
  }
}
