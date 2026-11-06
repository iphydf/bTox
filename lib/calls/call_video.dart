import 'package:btox/calls/call_protocol.dart';

enum VideoView { local, remote }

abstract interface class CallVideo {
  /// Start the camera after call audio has started. [onStopped] runs if the
  /// camera stops on its own (for example when another app claims it).
  Future<void> startCamera({
    required bool front,
    required void Function(I420Frame frame) onFrame,
    required void Function() onStopped,
  });

  Future<void> stopCamera();
}
