import 'package:btox/models/chat_view.dart';
import 'package:btox/models/crypto.dart';
import 'package:btox/models/id.dart';
import 'package:btox/models/persistence.dart';
import 'package:btox/services/message_notifier.dart';

/// A recorded notification (chat, title, newest message and account).
typedef Shown = (ChatRef, String?, String, String?);

/// Append each notification to [shown]. Format the newest message as "sender:
/// text" if a sender is set. Because multiple accounts are signed in, each
/// entry includes the account.
MessageNotifier fakeNotifier(
  List<Shown> shown, {
  Future<void> Function(Id<Profiles>, PublicKey, String, String?)? request,
  List<(EventId, String?)>? invited,
  List<EventId>? uninvited,
  List<PublicKey>? unrequested,
  List<ChatRef>? cancelled,
}) => MessageNotifier(
  (chat, title, messages, account) async {
    final (:sender, :text, time: _) = messages.last;
    shown.add((chat, title, sender == null ? text : '$sender: $text', account));
  },
  (chat) async => cancelled?.add(chat),
  request: request,
  unrequest: (from) async => unrequested?.add(from),
  invite: (_, id, _, from, _) async => invited?.add((id, from)),
  uninvite: (id) async => uninvited?.add(id),
)..signedInAccounts = 2;
