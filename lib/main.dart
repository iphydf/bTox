import 'package:btox/background_service.dart';
import 'package:btox/btox_app.dart';
import 'package:btox/calls/call_channel.dart';
import 'package:btox/db/database.dart';
import 'package:btox/flutter_log.dart';
import 'package:btox/logger.dart';
import 'package:btox/pages/chat_page.dart';
import 'package:btox/providers/database.dart';
import 'package:btox/providers/device_name.dart';
import 'package:btox/providers/provider_error_logger.dart';
import 'package:btox/services/message_notifier.dart';
import 'package:btox/services/push.dart';
import 'package:btox_call_media/btox_call_media.dart';
import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

const _logger = Logger(['Main']);

final _navigatorKey = GlobalKey<NavigatorState>();

void main(List<String> args) async {
  logToFlutter();
  await initializeService();
  await initializePush();
  // A push started bTox without the UI. The background service handles the
  // push.
  if (args.contains('--unifiedpush-bg')) {
    return;
  }
  final container = ProviderContainer(observers: const [ProviderErrorLogger()]);
  await handleNotificationTaps(
    (chat) => switch (_navigatorKey.currentState) {
      final navigator? => ChatPage.open(navigator, chat),
      null => null,
    },
    answer: (chat) async {
      // A video call answered here starts without the camera unless it
      // may use it.
      if (await BtoxCallMedia.instance.requestPermissions(camera: false)) {
        CallCommands.answer(chat.profile);
      }
    },
    // Friend requests and invites appear above the chat list for the profile.
    openRequests: (profile) async {
      _navigatorKey.currentState?.popUntil((route) => route.isFirst);
      final db = await container.read(databaseProvider.future);
      // A notification from version 1 names a contact instead.
      if ((await db.watchProfiles().first).any((p) => p.id == profile)) {
        await db.updateAppSettings(
          AppSettingsCompanion(currentProfile: Value(profile)),
        );
      }
    },
  );
  _logger.unawaited('name the links', _nameLinks(container));
  runApp(
    UncontrolledProviderScope(
      container: container,
      child: BtoxApp(navigatorKey: _navigatorKey),
    ),
  );
}

Future<void> _nameLinks(ProviderContainer container) async => nameLinks(
  await container.read(databaseProvider.future),
  await container.read(deviceNameProvider.future),
);
