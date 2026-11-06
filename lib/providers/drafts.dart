import 'dart:async';

import 'package:btox/attachments/attachments.dart';
import 'package:btox/db/database.dart';
import 'package:btox/logger.dart';
import 'package:btox/models/chat_view.dart';
import 'package:btox/models/content.dart';
import 'package:btox/models/crypto.dart';
import 'package:btox/models/id.dart';
import 'package:btox/models/persistence.dart';
import 'package:btox/providers/database.dart';
import 'package:flutter/widgets.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

part 'drafts.g.dart';

const _logger = Logger(['Drafts']);

const _kSaveDelay = Duration(milliseconds: 500);

/// In-memory draft state for a chat. Retaining it while the app runs avoids
/// losing text when leaving the chat or reopening it from a notification.
final class ChatDraft {
  final text = TextEditingController();
  final attachments = ValueNotifier<List<Content>>(const []);
  final replyingTo = ValueNotifier<Content?>(null);
  // Target peer for private messages in a group (null for normal group
  // messages).
  final privately = ValueNotifier<PublicKey?>(null);
  // The peer for the private message we are replying to. Because the reply
  // quotes that message, we clear the reply if the private recipient changes.
  PublicKey? _privateReply;

  ChatDraft() {
    privately.addListener(() {
      if (_privateReply != null && privately.value != _privateReply) {
        replyingTo.value = null;
      }
    });
    replyingTo.addListener(() {
      if (replyingTo.value == null) {
        _privateReply = null;
      }
    });
  }

  /// Reply to [content]. If [privately] is set, the reply is restricted to that
  /// peer.
  void reply(Content content, {PublicKey? privately}) {
    _privateReply = privately;
    replyingTo.value = content;
    if (privately != null) {
      this.privately.value = privately;
    }
  }

  PublicKey? get privateReply => _privateReply;

  bool get isEmpty =>
      text.text.isEmpty &&
      attachments.value.isEmpty &&
      replyingTo.value == null;

  // Don't persist replies to private messages (just like the private recipient
  // itself).
  (String, List<Content>, Content?) get _contents => (
    text.text,
    attachments.value,
    _privateReply == null ? replyingTo.value : null,
  );
}

/// Load the draft for [chat] from the database and save changes back to it.
@Riverpod(keepAlive: true)
ChatDraft chatDraft(Ref ref, ChatRef chat) {
  final draft = ChatDraft();
  Timer? timer;
  ref.onDispose(() => timer?.cancel());
  _logger.unawaited('keep a draft', () async {
    final db = await ref.read(databaseProvider.future);
    final stored = await db.getDraft(chat.profile, chat.graph);
    var saved = stored == null
        ? ('', const <Content>[], null)
        : (stored.message, stored.attachments, stored.replyingTo);
    // Skip restoring if the user already started typing.
    if (stored != null && draft.isEmpty) {
      draft.text.text = stored.message;
      // Backups do not include attachment files.
      draft.attachments.value = [
        for (final content in stored.attachments)
          if (content is! FileContent || attachmentExists(content.path))
            content,
      ];
      draft.replyingTo.value = stored.replyingTo;
    }

    void save() {
      final contents = draft._contents;
      if (contents == saved) {
        return;
      }
      saved = contents;
      final (message, attachments, replyingTo) = contents;
      _logger.unawaited(
        'save a draft',
        draft.isEmpty
            ? db.clearDraft(chat.profile, chat.graph)
            : db.setDraft(
                StoredDraft(
                  profileId: chat.profile,
                  graph: chat.graph,
                  message: message,
                  attachments: attachments,
                  replyingTo: replyingTo,
                ),
              ),
      );
    }

    void changed() {
      timer?.cancel();
      timer = Timer(_kSaveDelay, save);
    }

    for (final listenable in [
      draft.text,
      draft.attachments,
      draft.replyingTo,
    ]) {
      listenable.addListener(changed);
    }
    save();
  }());
  return draft;
}

@riverpod
Stream<Map<GraphId, StoredDraft>> drafts(Ref ref, Id<Profiles> id) =>
    watchDb(ref, (db) => db.watchDrafts(id));
