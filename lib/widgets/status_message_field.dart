import 'dart:convert';

import 'package:btox/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:toxcore/tox_constants.dart';

final class StatusMessageField extends StatelessWidget {
  final TextEditingController controller;

  const StatusMessageField({super.key, required this.controller});

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return TextFormField(
      key: const Key('statusMessageField'),
      autovalidateMode: AutovalidateMode.onUserInteraction,
      validator: (value) {
        value ??= '';
        if (utf8.encode(value).length > toxMaxStatusMessageLength) {
          return l10n.statusMessageLengthError(toxMaxStatusMessageLength);
        }

        return null;
      },
      decoration: InputDecoration(
        labelText: l10n.profileTextFieldUserStatusMessage,
      ),
      controller: controller,
      textInputAction: TextInputAction.next,
    );
  }
}
