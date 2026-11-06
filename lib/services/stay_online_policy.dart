import 'dart:async';

import 'package:btox/models/persistence.dart';
import 'package:btox/providers/profiles.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

part 'stay_online_policy.g.dart';

@Riverpod(keepAlive: true)
WhileClosed? whileClosed(Ref ref) =>
    ref.watch(appSettingsProvider).value?.whileClosed;

final class StayOnlinePolicy {
  final void Function() onStop;

  final void Function(bool) onAutoStartOnBoot;

  final Duration grace;

  /// The longest a wake keeps bTox online. A home that bTox can't reach
  /// doesn't keep it awake for longer.
  final Duration wakeLimit;

  int _uis = 0;
  bool _inCall = false;
  WhileClosed? _whileClosed;
  bool _allLinked = false;
  bool _caughtUp = false;
  Timer? _stopTimer;
  Timer? _awake;

  StayOnlinePolicy({
    required this.onStop,
    required this.onAutoStartOnBoot,
    this.grace = const Duration(seconds: 15),
    this.wakeLimit = const Duration(minutes: 2),
  }) {
    _update();
  }

  set uiCount(int count) {
    final joined = count > _uis;
    _uis = count;
    // A starting UI configures the service, resetting its boot mode.
    if (joined) {
      _assertAutoStartOnBoot();
    }
    _update();
  }

  /// Active calls continue running when the UI is closed.
  set inCall(bool value) {
    _inCall = value;
    _update();
  }

  set whileClosed(WhileClosed? value) {
    _whileClosed = value;
    _assertAutoStartOnBoot();
    _update();
  }

  /// Set to true if a home can wake every signed-in account.
  set allLinked(bool value) {
    _allLinked = value;
    _assertAutoStartOnBoot();
    _update();
  }

  /// Set to true while every linked account has caught up with its home. That
  /// ends a wake.
  set caughtUp(bool value) {
    _caughtUp = value;
    if (value) {
      _awake?.cancel();
      _awake = null;
    }
    _update();
  }

  /// A home woke bTox: stay online until every linked account has caught up,
  /// for at most [wakeLimit].
  void wake() {
    if (_caughtUp) {
      return;
    }
    _awake?.cancel();
    _awake = Timer(wakeLimit, () {
      _awake = null;
      _update();
    });
    _update();
  }

  void dispose() {
    _stopTimer?.cancel();
    _stopTimer = null;
    _awake?.cancel();
    _awake = null;
  }

  /// Whether bTox stays online while closed. Only homes wake accounts, so a
  /// local account stays online in place of being woken.
  bool get _staysOnline => switch (_whileClosed) {
    WhileClosed.stayOnline => true,
    WhileClosed.wake => !_allLinked,
    WhileClosed.offline || null => false,
  };

  void _assertAutoStartOnBoot() {
    if (_whileClosed != null) {
      onAutoStartOnBoot(_staysOnline);
    }
  }

  void _update() {
    if (_uis > 0 || _inCall || _awake != null || _staysOnline) {
      _stopTimer?.cancel();
      _stopTimer = null;
    } else {
      _stopTimer ??= Timer(grace, onStop);
    }
  }
}
