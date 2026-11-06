import 'dart:convert';

import 'package:btox/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:toxcore/tox_constants.dart';

final class FriendRequestMessageField extends StatelessWidget {
  final TextEditingController controller;
  final void Function() onEditingComplete;

  const FriendRequestMessageField({
    super.key,
    required this.controller,
    required this.onEditingComplete,
  });

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return TextFormField(
      key: const Key('friendRequestMessageField'),
      autovalidateMode: AutovalidateMode.onUserInteraction,
      validator: (value) {
        if (value == null || value.isEmpty) {
          return l10n.messageEmptyError;
        }
        final length = utf8.encode(value).length;
        if (length > toxMaxFriendRequestLength) {
          return l10n.addContactMessageLengthError(
            toxMaxFriendRequestLength,
            length,
          );
        }
        return null;
      },
      decoration: InputDecoration(labelText: l10n.message),
      onEditingComplete: onEditingComplete,
      controller: controller,
      textInputAction: TextInputAction.send,
    );
  }
}
