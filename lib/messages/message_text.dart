import 'dart:convert';
import 'dart:typed_data';

import 'package:btox/models/crypto.dart';

/// Decode message [bytes] as UTF-8 text.
String plainText(Uint8List bytes) => utf8.decode(bytes, allowMalformed: true);

/// Format message text for display. Null bytes are shown as `\0` so they don't
/// truncate the text. If [hideAfterZero] is true, any bytes after the first
/// null byte are replaced by their byte count (e.g. `hi\0[12 bytes]`).
String shownText(String text, {required bool hideAfterZero}) {
  final zero = text.indexOf('\u0000');
  if (hideAfterZero && zero >= 0) {
    final rest = utf8.encode(text.substring(zero + 1)).length;
    return '${text.substring(0, zero)}\\0[$rest bytes]';
  }
  return text.replaceAll('\u0000', r'\0');
}

/// Controls message text formatting for a profile. In friend chats listed here,
/// bytes after a null byte are replaced by their byte count.
final class MessageTexts {
  final Set<GraphId> _hidingAfterZero;

  const MessageTexts(this._hidingAfterZero);

  /// Create from the list of chat IDs stored in profile settings.
  MessageTexts.hiding(List<String> chats)
    : _hidingAfterZero = {for (final chat in chats) GraphId.fromJson(chat)};

  static const plain = MessageTexts({});

  @override
  bool operator ==(Object other) =>
      other is MessageTexts &&
      other._hidingAfterZero.length == _hidingAfterZero.length &&
      other._hidingAfterZero.containsAll(_hidingAfterZero);

  @override
  int get hashCode => Object.hashAllUnordered(_hidingAfterZero);

  /// Decode and format message [bytes] for [chat].
  String read(Uint8List bytes, GraphId chat) => shownText(
    plainText(bytes),
    hideAfterZero: _hidingAfterZero.contains(chat),
  );
}
