import 'package:toxcore/ffi/tox_library.dart';
import 'package:toxcore/tox_av.dart' as api;

/// Web browsers do not support toxav callbacks.
abstract final class ToxAvFfi extends api.ToxAv {
  factory ToxAvFfi(ToxLibrary lib, Pointer<Tox> tox) =>
      throw UnsupportedError('Calls are not supported on the web');

  void kill();
}
