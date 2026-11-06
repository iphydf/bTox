import 'dart:ui' show PlatformDispatcher;

import 'package:btox/l10n/generated/app_localizations.dart';
import 'package:flutter/widgets.dart';

/// For where there's no UI to take them from.
AppLocalizations systemL10n() => lookupAppLocalizations(
  basicLocaleListResolution(
    PlatformDispatcher.instance.locales,
    AppLocalizations.supportedLocales,
  ),
);
