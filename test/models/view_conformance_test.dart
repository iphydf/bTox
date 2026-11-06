// Runs the view cases of test/sync/conformance/view.json and view_random.json
// against the chat log. Every client runs them, to show chats alike.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:btox/messages/message_text.dart';
import 'package:btox/models/chat_log.dart';
import 'package:btox/models/chat_view.dart';
import 'package:btox/models/content.dart';
import 'package:btox/models/crypto.dart';
import 'package:btox/models/persistence.dart' show FileState;
import 'package:btox/sync/event.dart';
import 'package:convert/convert.dart';
import 'package:flutter_test/flutter_test.dart';

/// Run the chat view model on the events in test case [c] and return the
/// expected JSON format.
List<Map<String, Object>> _view(Map<String, dynamic> c) {
  final events = [
    for (final e in c['events'] as List)
      (() {
        final bytes = Uint8List.fromList(hex.decode(e['bytes'] as String));
        return (EventId.of(bytes), SyncEvent.decode(bytes));
      })(),
  ];
  // Map refused event IDs to the refusal reason from the home device.
  final refusals = {
    for (final (_, event) in events)
      if (event.content case Refused(:final event, :final reason))
        event: reason,
  };
  final entries = ChatLog(
    MessageTexts.plain,
    group: c['chat']['group'] != null,
  ).update(events);
  final notices = [
    for (final entry in entries)
      if (entry.notice) (entry.content as TextContent).text,
  ];
  return [
    for (final entry in entries)
      if (!entry.notice)
        () {
          final failed =
              entry.delivery == ChatContentState.failed ||
              entry.file?.state == FileState.cancelled;
          final reason = refusals[entry.event];
          return {
            'kind': entry.content is FileContent ? 'file' : 'text',
            'text': switch (entry.content) {
              FileContent(:final name) => name,
              TextContent(:final text) => text,
              _ => '',
            },
            'mine': entry.mine,
            'state': switch (entry.delivery) {
              _ when !entry.mine => 'received',
              _ when failed => 'failed',
              ChatContentState.sent => 'sent',
              ChatContentState.delivered ||
              ChatContentState.seen => 'delivered',
              _ => 'pending',
            },
            if (failed && reason != null && notices.contains(reason))
              'reason': reason,
          };
        }(),
  ];
}

void main() {
  for (final name in ['view.json', 'view_random.json']) {
    final file =
        jsonDecode(File('test/sync/conformance/$name').readAsStringSync())
            as Map<String, dynamic>;
    for (final c in file['views'] as List) {
      test(c['name'] as String, () {
        expect(
          _view(c as Map<String, dynamic>),
          c['view'],
          reason: '${c['story'] ?? ''}',
        );
      });
    }
  }
}
