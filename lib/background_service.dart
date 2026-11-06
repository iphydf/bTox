import 'dart:async';
import 'dart:ui';

import 'package:btox/calls/call_channel.dart';
import 'package:btox/db/database.dart';
import 'package:btox/flutter_log.dart';
import 'package:btox/l10n/system_l10n.dart';
import 'package:btox/logger.dart';
import 'package:btox/models/chat_view.dart';
import 'package:btox/models/connection_status.dart';
import 'package:btox/models/id.dart';
import 'package:btox/models/persistence.dart';
import 'package:btox/platform/any_platform.dart';
import 'package:btox/providers/database.dart';
import 'package:btox/providers/profiles.dart';
import 'package:btox/providers/provider_error_logger.dart';
import 'package:btox/services/connection_status_channel.dart';
import 'package:btox/services/message_notifier.dart';
import 'package:btox/services/stay_online_policy.dart';
import 'package:btox/services/tox_session.dart';
import 'package:flutter/material.dart';
import 'package:flutter_background_service/flutter_background_service.dart';
import 'package:riverpod/riverpod.dart';

const _logger = Logger(['BackgroundService']);

Future<void> initializeService() async {
  // On desktop and web, the UI opens the database and runs Tox itself.
  if (!AnyPlatform.instance.isMobile) {
    return;
  }

  WidgetsFlutterBinding.ensureInitialized();
  final service = FlutterBackgroundService();

  await service.configure(
    iosConfiguration: IosConfiguration(
      autoStart: true,
      onForeground: _onStart,
      onBackground: _onIosBackground,
    ),
    androidConfiguration: AndroidConfiguration(
      autoStart: true,
      onStart: _onStart,
      isForegroundMode: true,
      // The service sets this from the stay-online setting.
      autoStartOnBoot: false,
      // Android uses the app name when the notification title is empty.
      initialNotificationTitle: '',
      initialNotificationContent: connectionStatusText(systemL10n(), null),
      foregroundServiceTypes: [AndroidForegroundType.remoteMessaging],
    ),
  );
}

/// Restart the background service if it stopped (this can happen right when the
/// UI resumes).
Future<void> ensureServiceRunning() async {
  final service = FlutterBackgroundService();
  if (!await service.isRunning()) {
    _logger.i('Starting the background service again');
    await service.startService();
  }
}

/// Tells the background service which chat is on screen, if any.
void reportOpenChat(ChatRef? chat) {
  if (AnyPlatform.instance.isMobile) {
    FlutterBackgroundService().invoke('openChat', {'chat': chat?.key});
  }
}

@pragma('vm:entry-point')
Future<bool> _onIosBackground(ServiceInstance service) async {
  logToFlutter();
  _logger.d('Processing iOS background fetch');

  WidgetsFlutterBinding.ensureInitialized();
  DartPluginRegistrant.ensureInitialized();

  return true;
}

@pragma('vm:entry-point')
void _onStart(ServiceInstance service) async {
  logToFlutter();
  _logger.d('Starting background service');
  DartPluginRegistrant.ensureInitialized();

  service.on('openChat').listen((args) {
    final key = args?['chat'] as String?;
    _BackgroundService.instance.openChat = key == null
        ? null
        : ChatRef.ofKey(key);
  });

  await _BackgroundService.instance.start(
    onStatuses: (statuses, names) {
      if (service is AndroidServiceInstance) {
        final l10n = systemL10n();
        showServiceNotification(
          connectionSummaryText(l10n, statuses.values),
          connectionStatusLines(l10n, statuses, names),
        );
      }
    },
    onStop: () {
      _BackgroundService.instance.stop();
      service.stopSelf();
      _logger.d('Background process is now stopped');
    },
    onAutoStartOnBoot: (value) {
      if (service is AndroidServiceInstance) {
        service.setAutoStartOnBootMode(value);
      }
    },
  );
}

final class _BackgroundService {
  static final _BackgroundService instance = _BackgroundService._();
  ProviderContainer? _container;
  ConnectionStatusPublisher? _publisher;
  StayOnlinePolicy? _policy;
  MessageNotifier? _notifier;
  StreamSubscription<List<Push>>? _pushes;

  _BackgroundService._();

  Future<void> start({
    required void Function(
      ConnectionStatuses statuses,
      Map<Id<Profiles>, String> names,
    )
    onStatuses,
    required void Function() onStop,
    required void Function(bool) onAutoStartOnBoot,
  }) async {
    if (_container != null) {
      return;
    }

    final policy = _policy = StayOnlinePolicy(
      onStop: onStop,
      onAutoStartOnBoot: onAutoStartOnBoot,
    );
    CallHost.instance.onBusy = (busy) => policy.inCall = busy;
    final notifier = _notifier = AnyPlatform.instance.isAndroid
        ? await MessageNotifier.android()
        : null;
    final publisher = _publisher = ConnectionStatusPublisher(
      onSubscribersChanged: (count) {
        policy.uiCount = count;
        if (count == 0) {
          notifier?.openChat = null;
        }
      },
    );
    final container = _container = ProviderContainer(
      observers: const [ProviderErrorLogger()],
      overrides: [
        databaseProvider.overrideWith(hostedDatabase),
        messageNotifierProvider.overrideWithValue(notifier),
      ],
    );
    // Ensure the database remains open while the service runs.
    container.listen(databaseProvider, (_, _) {});
    container.listen(
      whileClosedProvider,
      (_, whileClosed) => policy.whileClosed = whileClosed,
      fireImmediately: true,
    );
    container.listen(signedInProfilesProvider, (_, profiles) {
      notifier?.signedInAccounts = profiles.length;
      policy.allLinked = profiles.every((profile) => profile.home != null);
    }, fireImmediately: true);
    _pushes = (await container.read(
      databaseProvider.future,
    )).watchPushes().listen((pushes) => _take(container, policy, pushes));
    container.listen(toxSessionsProvider, (_, statuses) {
      final linked = [
        for (final profile in container.read(signedInProfilesProvider))
          if (profile.home != null) profile.id,
      ];
      policy.caughtUp =
          linked.isNotEmpty &&
          linked.every((profile) => statuses[profile]?.home?.caughtUp ?? false);
      publisher.publish(statuses);
      onStatuses(statuses, {
        for (final profile in container.read(signedInProfilesProvider))
          profile.id: profile.settings.nickname,
      });
    }, fireImmediately: true);
  }

  set openChat(ChatRef? chat) => _notifier?.openChat = chat;

  /// Wake up for [pushes]. The linked accounts then sync with their homes.
  Future<void> _take(
    ProviderContainer container,
    StayOnlinePolicy policy,
    List<Push> pushes,
  ) async {
    if (pushes.isEmpty) {
      return;
    }
    policy.wake();
    await (await container.read(
      databaseProvider.future,
    )).dropPushes(pushes.map((push) => push.id));
  }

  void stop() {
    if (_pushes case final pushes?) {
      _logger.unawaited('stop taking pushes', pushes.cancel());
    }
    _pushes = null;
    CallHost.instance.onBusy = null;
    _policy?.dispose();
    _policy = null;
    _container?.dispose();
    _container = null;
    _publisher?.close();
    _publisher = null;
    _notifier = null;
  }
}
