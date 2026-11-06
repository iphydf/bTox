import 'dart:typed_data';

import 'package:toxcore/messagepack.dart';

/// The maximum millisecond offset from the epoch in either direction that a
/// date supports.
const maxTime = 8640000000000000;

/// Return [ms] if it is a valid date timestamp; otherwise throw a
/// [FormatException].
int checkTime(int ms) => ms >= -maxTime && ms <= maxTime
    ? ms
    : throw const FormatException('Time out of range');

final class ArrayWriter {
  final _items = <void Function(Packer)>[];

  ArrayWriter _add(void Function(Packer) write) {
    _items.add(write);
    return this;
  }

  ArrayWriter uint(int value) {
    RangeError.checkNotNegative(value);
    return _add((p) => p.packInt(value));
  }

  ArrayWriter sint(int value) => _add((p) => p.packInt(value));

  ArrayWriter flag(bool value) => _add((p) => p.packBool(value));

  ArrayWriter bin(List<int> value) => _add((p) => p.packBinary(value));

  ArrayWriter string(String value) => _add((p) => p.packString(value));

  // An absent value is [] and a present one [value].
  ArrayWriter optBin(List<int>? value) =>
      array(value == null ? ArrayWriter() : ArrayWriter().bin(value));

  ArrayWriter optString(String? value) =>
      array(value == null ? ArrayWriter() : ArrayWriter().string(value));

  ArrayWriter optUint(int? value) =>
      array(value == null ? ArrayWriter() : ArrayWriter().uint(value));

  ArrayWriter optArray(ArrayWriter? value) =>
      array(value == null ? ArrayWriter() : ArrayWriter().array(value));

  ArrayWriter array(ArrayWriter value) => _add(value._write);

  /// A value encoded already.
  ArrayWriter raw(Uint8List value) => _add((p) => p.packRaw(value));

  void _write(Packer packer) {
    packer.packListLength(_items.length);
    for (final write in _items) {
      write(packer);
    }
  }

  Uint8List encode() {
    final packer = Packer();
    _write(packer);
    return packer.takeBytes();
  }
}

final class Fields {
  final Unpacker _unpacker;
  int _left;

  Fields(this._unpacker) : _left = _unpacker.unpackListLength();

  void _next() {
    if (_left == 0) {
      throw const FormatException('Missing field');
    }
    _left--;
  }

  T _required<T>(T? value) =>
      value ?? (throw const FormatException('Missing value'));

  int uint() {
    _next();
    final value = _required(_unpacker.unpackInt());
    if (value < 0) {
      throw const FormatException('Negative value');
    }
    return value;
  }

  int sint() {
    _next();
    return _required(_unpacker.unpackInt());
  }

  bool flag() {
    _next();
    return _required(_unpacker.unpackBool());
  }

  Uint8List bin() {
    _next();
    return _required(_unpacker.unpackBinary());
  }

  String string() {
    _next();
    return _required(_unpacker.unpackString());
  }

  /// A field written by [ArrayWriter.optBin] and the like. Missing at the
  /// end, as in older encodings, it's absent too.
  T? opt<T>(T Function(Fields) read) {
    if (_left == 0) {
      return null;
    }
    if (!_unpacker.hasList) {
      throw const FormatException('Not an option');
    }
    final option = array();
    final value = switch (option._left) {
      0 => null,
      1 => read(option),
      _ => throw const FormatException('Not an option'),
    };
    option.exact();
    return value;
  }

  Uint8List? optBin() => opt((f) => f.bin());

  String? optString() => opt((f) => f.string());

  int? optUint() => opt((f) => f.uint());

  /// A flag added to a struct later: false when missing, as in older
  /// encodings.
  bool laterFlag() => _left > 0 && flag();

  /// See [readVariant].
  T variant<T>(
    T? Function(int tag, Fields payload) known,
    T Function(int) unknown,
  ) {
    _next();
    return readVariant(_unpacker, known, unknown);
  }

  /// Read the next value as raw encoded bytes.
  Uint8List raw() {
    _next();
    return _unpacker.takeValue();
  }

  /// Read a struct of fields and skip any extra fields unknown to this version.
  T fields<T>(T Function(Fields) read) {
    final fields = array();
    final value = read(fields);
    fields.end();
    return value;
  }

  /// Read a tuple containing exactly the items consumed by [read].
  T tuple<T>(T Function(Fields) read) {
    final items = array();
    final value = read(items);
    items.exact();
    return value;
  }

  /// Call [end] on it before reading on here.
  Fields array() {
    _next();
    return Fields(_unpacker);
  }

  List<T> list<T>(T Function(Fields) item) {
    final list = array();
    final items = <T>[];
    while (list._left > 0) {
      items.add(item(list));
    }
    return items;
  }

  /// Skips the fields this version doesn't know.
  void end() {
    while (_left > 0) {
      _left--;
      _unpacker.skip();
    }
  }

  /// Require no unread fields (for tuples and variants that never add fields).
  void exact() {
    if (_left != 0) {
      throw const FormatException('Unexpected fields');
    }
  }
}

/// Decode an enum value from a bare tag or `[tag, payload]`. [known] reads the
/// payload from [Fields] or returns null for an unknown tag. We skip the
/// payload for unknown tags and call [unknown].
T readVariant<T>(
  Unpacker unpacker,
  T? Function(int tag, Fields payload) known,
  T Function(int tag) unknown,
) {
  if (!unpacker.hasList) {
    return unknown(
      unpacker.unpackInt() ?? (throw const FormatException('Missing tag')),
    );
  }
  final variant = Fields(unpacker);
  final tag = variant.uint();
  final value = known(tag, variant);
  if (value == null) {
    variant.end();
    return unknown(tag);
  }
  variant.exact();
  return value;
}

/// Decode a `#[tox(lenient)]` enum value from `[kind, [fields]]`. [known] reads
/// the fields for a supported kind. If the kind is unknown or decoding fails,
/// we call [unknown].
T readLenient<T>(
  Unpacker unpacker,
  T? Function(int kind, Fields fields) known,
  T Function(int kind) unknown,
) => readVariant(unpacker, (kind, payload) {
  if (payload._left != 1) {
    return null;
  }
  payload._next();
  try {
    return decodeExact(payload._unpacker.takeValue(), (unpacker) {
      final fields = Fields(unpacker);
      final value = known(kind, fields);
      fields.end();
      return value;
    });
  } on FormatException {
    return null;
  }
}, unknown);

/// A decoded value paired with its original encoded bytes. Writing the original
/// bytes preserves fields unknown to this version. Equality compares only the
/// decoded value.
final class Kept<T> {
  final T value;
  final Uint8List? bytes;

  const Kept(this.value) : bytes = null;

  const Kept.read(this.value, Uint8List this.bytes);

  @override
  bool operator ==(Object other) => other is Kept<T> && other.value == value;

  @override
  int get hashCode => value.hashCode;

  @override
  String toString() => 'Kept($value)';
}

/// Return the encoded struct [edited] with any extra trailing fields from [old]
/// appended. This preserves fields written by newer versions when updating a
/// struct.
Uint8List carry(Uint8List old, Uint8List edited) {
  final (oldFields, newFields) = (Unpacker(old), Unpacker(edited));
  final (had, has) = (
    oldFields.unpackListLength(),
    newFields.unpackListLength(),
  );
  if (had <= has) {
    return edited;
  }
  for (var i = 0; i < has; i++) {
    oldFields.skip();
  }
  final packer = Packer()..packListLength(had);
  for (final fields in [newFields, oldFields]) {
    while (!fields.isDone) {
      packer.packRaw(fields.takeValue());
    }
  }
  return packer.takeBytes();
}

/// Decode a single value from [bytes] and reject trailing bytes.
T decodeExact<T>(Uint8List bytes, T Function(Unpacker) read) {
  final unpacker = Unpacker(bytes);
  final T value;
  try {
    value = read(unpacker);
  } on ArgumentError catch (e) {
    // Such as a key of the wrong length.
    throw FormatException('Invalid value: ${e.message}');
  }
  if (!unpacker.isDone) {
    throw const FormatException('Trailing bytes after value');
  }
  return value;
}
