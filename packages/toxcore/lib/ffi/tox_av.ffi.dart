import 'package:toxcore/ffi/tox_library.dart';
import 'package:toxcore/tox_api.dart' as api;
import 'package:toxcore/tox_av.dart' as api;
import 'package:toxcore/tox_av_callbacks.dart';
import 'package:toxcore/tox_errors.dart' as api;

final class ToxAvFfi extends api.ToxAv with api.ToxAvFfiApi {
  @override
  final ToxLibrary lib;

  Pointer<ToxAV> _pointer;

  /// Calls after [kill] throw, rather than pass toxav a null ToxAV.
  @override
  Pointer<ToxAV> get pointer =>
      _pointer == nullptr ? throw StateError('The ToxAV was killed') : _pointer;

  final AvEventCollector _events;

  factory ToxAvFfi(ToxLibrary lib, Pointer<Tox> tox) {
    final err = lib.allocator<CEnum>();
    try {
      final av = lib.ffi.toxav_new(tox, err);
      if (err.value != 0) {
        throw api.ApiException(
          api.AvNewError.fromValue(err.value),
          'toxav_new',
        );
      }
      return ToxAvFfi._(lib, av);
    } finally {
      lib.allocator.free(err);
    }
  }

  ToxAvFfi._(this.lib, this._pointer)
    : _events = AvEventCollector(lib.ffi, _pointer);

  @override
  List<api.AvEvent> iterate() {
    lib.ffi.toxav_iterate(pointer);
    final events = [..._events.events];
    _events.events.clear();
    return events;
  }

  /// Call before killing the parent Tox instance.
  void kill() {
    lib.ffi.toxav_kill(pointer);
    _pointer = nullptr;
    _events.close();
  }
}
