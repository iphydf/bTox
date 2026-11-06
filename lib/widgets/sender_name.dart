import 'dart:convert';

import 'package:btox/l10n/generated/app_localizations.dart';
import 'package:btox/models/chat_texts.dart';
import 'package:btox/models/crypto.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';

/// Display a group message sender name in a consistent colour. The colour stays
/// the same for a given [author] regardless of display name (or matches the
/// name when no key is available).
final class SenderName extends StatelessWidget {
  final String name;
  final PublicKey? author;

  const SenderName(this.name, {super.key, this.author});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final hash = sha256.convert(author?.bytes ?? utf8.encode(name)).bytes;
    final hue = (hash[0] << 8 | hash[1]) / 0xffff * 360;
    final light = theme.brightness == Brightness.dark;
    return Text(
      memberName(AppLocalizations.of(context)!, name, author),
      style: theme.textTheme.labelLarge?.copyWith(
        color: HSLColor.fromAHSL(1, hue, 0.6, light ? 0.75 : 0.4).toColor(),
        fontWeight: FontWeight.w600,
      ),
    );
  }
}
