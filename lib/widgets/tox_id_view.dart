import 'package:btox/l10n/generated/app_localizations.dart';
import 'package:btox/models/crypto.dart';
import 'package:btox/widgets/copy_text.dart';
import 'package:flutter/material.dart';
import 'package:qr_flutter/qr_flutter.dart';

void copyToxId(BuildContext context, ToxAddress address) => copyText(
  ScaffoldMessenger.of(context),
  address.toJson(),
  AppLocalizations.of(context)!.toxIdCopied,
);

/// Our own Tox ID with a copy button.
final class ToxIdView extends StatelessWidget {
  final ToxAddress address;

  const ToxIdView({super.key, required this.address});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ListTile(
      title: SelectableText(
        address.toJson(),
        style: theme.textTheme.bodyMedium?.copyWith(fontFamily: 'monospace'),
      ),
      trailing: IconButton(
        icon: const Icon(Icons.copy),
        tooltip: AppLocalizations.of(context)!.copyToxId,
        onPressed: () => copyToxId(context, address),
      ),
    );
  }
}

final class ToxIdQrCode extends StatelessWidget {
  final ToxAddress address;

  const ToxIdQrCode({super.key, required this.address});

  @override
  Widget build(BuildContext context) =>
      // Match the qTox format so qTox users can scan this QR code.
      QrImageView(
        data: 'tox:${address.toJson()}',
        size: 200,
        backgroundColor: Colors.white,
      );
}
