import 'package:btox/models/crypto.dart';
import 'package:btox/sync/codec.dart';
import 'package:freezed_annotation/freezed_annotation.dart';
import 'package:toxcore/messagepack.dart';

export 'package:btox/sync/codec.dart' show Kept;

part 'setting.freezed.dart';

const _scopeAccount = 0;
const _scopeConversation = 1;

/// The target a setting applies to.
@freezed
sealed class Scope with _$Scope {
  const factory Scope.account() = AccountScope;
  const factory Scope.conversation(GraphId graph) = ConversationScope;

  /// From a newer version: applies to nothing here.
  const factory Scope.unknown(int tag) = UnknownScope;
}

/// Encoding used when sending pictures in a conversation.
enum PictureEncoding { original, qoi }

/// A setting, by kind. A scope has at most one of each kind.
@freezed
sealed class Setting with _$Setting {
  /// The conversation doesn't notify until [until], or ever where it's null,
  /// but for messages naming the account where [mentions].
  const factory Setting.mute({DateTime? until, required bool mentions}) = Mute;

  const factory Setting.pictureFormat(PictureEncoding format) = PictureFormat;

  /// A setting with an unknown kind or undecodable payload. We preserve and
  /// forward the bytes without applying the setting.
  const factory Setting.unknown(int kind) = UnknownSetting;

  static const muteKind = 0;
  static const pictureFormatKind = 1;

  const Setting._();

  int get kind => switch (this) {
    Mute() => muteKind,
    PictureFormat() => pictureFormatKind,
    UnknownSetting(:final kind) => kind,
  };
}

extension MuteHolds on Mute {
  bool holdsAt(DateTime now) => until?.isAfter(now) ?? true;
}

// Encode an account scope as a bare tag and a conversation scope as
// `[tag, graph]`.
ArrayWriter addScope(ArrayWriter into, Scope scope) => switch (scope) {
  AccountScope() => into.uint(_scopeAccount),
  ConversationScope(:final graph) => into.array(
    ArrayWriter().uint(_scopeConversation).bin(graph.bytes),
  ),
  // Never re-encode; the store preserves the original received bytes.
  UnknownScope() => throw StateError('Unknown scopes are not written'),
};

Scope readScope(Fields f) => f.variant<Scope>(
  (tag, s) => switch (tag) {
    _scopeConversation => Scope.conversation(GraphId(s.bin())),
    _ => null,
  },
  (tag) => tag == _scopeAccount ? const Scope.account() : Scope.unknown(tag),
);

ArrayWriter _fields(Setting setting) => switch (setting) {
  Mute(:final until, :final mentions) =>
    ArrayWriter().optUint(until?.millisecondsSinceEpoch).flag(mentions),
  PictureFormat(:final format) => ArrayWriter().uint(format.index),
  // Never re-encode; the store preserves the original received bytes.
  UnknownSetting() => throw StateError('Unknown settings are not written'),
};

// Encode as `[kind, [fields]]`. Always wrap fields in an array so future
// versions can add fields. Write preserved settings verbatim as raw bytes.
ArrayWriter addSetting(ArrayWriter into, Kept<Setting> setting) =>
    switch (setting.bytes) {
      final bytes? => into.raw(bytes),
      null => into.array(
        ArrayWriter().uint(setting.value.kind).array(_fields(setting.value)),
      ),
    };

Kept<Setting> readSetting(Fields f) {
  final bytes = f.raw();
  return Kept.read(
    decodeExact(
      bytes,
      (unpacker) => readLenient<Setting>(
        unpacker,
        (kind, s) => switch (kind) {
          Setting.muteKind => Setting.mute(
            until: switch (s.optUint()) {
              final ms? => DateTime.fromMillisecondsSinceEpoch(ms),
              null => null,
            },
            mentions: s.flag(),
          ),
          // Fall back to sending original pictures for unknown formats.
          Setting.pictureFormatKind => Setting.pictureFormat(
            PictureEncoding.values.elementAtOrNull(s.uint()) ??
                PictureEncoding.original,
          ),
          _ => null,
        },
        Setting.unknown,
      ),
    ),
    bytes,
  );
}

extension KeptSetting on Kept<Setting> {
  /// Replace this setting with [setting] while preserving any extra trailing
  /// fields from the original bytes (for the same kind).
  Kept<Setting> withSetting(Setting setting) {
    var fields = _fields(setting).encode();
    if (bytes case final bytes?) {
      final old = Unpacker(bytes);
      if (old.unpackListLength() == 2 && old.unpackInt() == setting.kind) {
        fields = carry(old.takeValue(), fields);
      }
    }
    return Kept.read(
      setting,
      (Packer()
            ..packListLength(2)
            ..packInt(setting.kind)
            ..packRaw(fields))
          .takeBytes(),
    );
  }
}
