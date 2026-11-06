import 'package:btox/db/database.dart';
import 'package:btox/l10n/generated/app_localizations.dart';
import 'package:btox/logger.dart';
import 'package:btox/models/id.dart';
import 'package:btox/models/persistence.dart';
import 'package:btox/providers/database.dart';
import 'package:btox/sync/event.dart';
import 'package:btox/sync/fact.dart';
import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

const _logger = Logger(['DatabaseWrite']);

extension DatabaseWrite on WidgetRef {
  /// Run [change] against the database and return whether it succeeded. On
  /// failure, show [failed] (or a generic error) using [context].
  Future<bool> write(
    BuildContext context,
    Future<void> Function(Database db) change, {
    String? failed,
  }) async {
    // Capture these now because the page may close while awaiting.
    final messenger = ScaffoldMessenger.maybeOf(context);
    final message = failed ?? AppLocalizations.of(context)!.saveFailed;
    final database = read(databaseProvider.future);
    try {
      await change(await database);
      return true;
    } on Object catch (e, stackTrace) {
      _logger.e('Failed to save: $e', stackTrace);
      messenger?.showSnackBar(SnackBar(content: Text(message)));
      return false;
    }
  }
}

/// Ask the home device to apply this fact in Tox; the UI updates once Tox
/// reports the new state.
Future<bool> wantFact(
  BuildContext context,
  WidgetRef ref,
  Id<Profiles> profile,
  Subject subject,
  FactValue value,
) => ref.write(
  context,
  (db) => db.addIntent(profile, Wish(subject: subject, value: value)),
);
