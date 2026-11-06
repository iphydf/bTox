import 'package:toxcore/tox_api.dart';
import 'package:toxcore/tox_av_events.dart';

export 'package:toxcore/tox_av_events.dart';

abstract class ToxAv implements ToxAvApi {
  const ToxAv();

  /// Poll and return pending ToxAV (and toxcore) events since the last call.
  List<AvEvent> iterate();
}
