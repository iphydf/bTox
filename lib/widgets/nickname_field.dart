import 'dart:convert';

import 'package:btox/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:toxcore/tox_constants.dart';

final class NicknameField extends StatelessWidget {
  final TextEditingController controller;

  const NicknameField({super.key, required this.controller});

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return TextFormField(
      key: const Key('nicknameField'),
      autovalidateMode: AutovalidateMode.onUserInteraction,
      validator: (value) {
        value ??= '';
        if (value.isEmpty || utf8.encode(value).length > toxMaxNameLength) {
          return l10n.nickLengthError(toxMaxNameLength);
        }

        return null;
      },
      decoration: InputDecoration(labelText: l10n.profileTextFieldNick),
      controller: controller,
      textInputAction: TextInputAction.next,
    );
  }
}
